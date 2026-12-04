//! Runs a test ROM and decides whether it passed by looking at the emulator's state, including cart RAM,
//! registers, memory or the screen. Tests can provide their reports differently, see const `suites`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const gb = @import("gez.zig");
const Gameboy = gb.Gameboy;
const Cart = gb.Cart;
const IO = @import("memory.zig").IO;
const Ppu = @import("ppu.zig").Ppu;
const Shade = gb.Shade;
const png = @import("png.zig");

pub const FramesPerSecond = 60; // close enough, it's really ~59.7

/// How a ROM says whether it passed
pub const Check = enum {
    /// Blargg: status in cart RAM at $A000 (0x80 while running, 0 passed, else failed), then
    /// the signature DE B0 61, then text. ROMs without cart RAM send the text over serial.
    blargg,
    /// Mooneye: B, C, D, E, H, L hold 3, 5, 8, 13, 21, 34 when passed, 0x42 when failed
    fibonacci,
    /// AGE: the same when passed, but only B = 0 when failed, with what it measured on screen
    age,
    /// GBMicrotest: 0xFF82 is 0x01 when passed and 0xFF when failed
    gbmicrotest,
    /// gez's own: Mooneye's when passed, and B, C, L are 0x42 when failed, with D the check
    /// that failed, E what it read and H what it expected
    gez,
    /// the screen matches the `.png` next to the ROM
    screenshot,
};

/// When to stop and look at the result
pub const Stop = enum {
    /// as soon as there is one
    result,
    /// at the first `LD B,B`, which test ROMs use as a breakpoint to say they're done
    breakpoint,
    /// after `Suite.frames`, for ROMs that draw their result and loop forever
    time,
};

pub const Suite = struct {
    /// directory in roms/test
    dir: []const u8,
    check: Check,
    stop: Stop,
    /// time limit, or when to look for `.time`. Counted from the end of the bootrom.
    frames: u32,
};

/// How each suite reports and how long it takes: https://github.com/c-sp/game-boy-test-roms
/// A ROM with a `.png` next to it is always checked against the screen.
pub const suites = [_]Suite{
    .{ .dir = "blargg", .check = .blargg, .stop = .result, .frames = 90 * FramesPerSecond },
    .{ .dir = "mooneye-test-suite", .check = .fibonacci, .stop = .breakpoint, .frames = 30 * FramesPerSecond },
    .{ .dir = "age-test-roms", .check = .age, .stop = .breakpoint, .frames = 30 * FramesPerSecond },
    .{ .dir = "gbmicrotest", .check = .gbmicrotest, .stop = .result, .frames = 1 * FramesPerSecond },
    .{ .dir = "dmg-acid2", .check = .screenshot, .stop = .breakpoint, .frames = 10 * FramesPerSecond },
    .{ .dir = "mealybug-tearoom-tests", .check = .screenshot, .stop = .breakpoint, .frames = 10 * FramesPerSecond },
    .{ .dir = "bully", .check = .screenshot, .stop = .time, .frames = 30 },
    .{ .dir = "strikethrough", .check = .screenshot, .stop = .time, .frames = 30 },
    .{ .dir = "turtle-tests", .check = .screenshot, .stop = .time, .frames = 30 },
    .{ .dir = "scribbltests", .check = .screenshot, .stop = .time, .frames = 300 },
    .{ .dir = "little-things-gb", .check = .screenshot, .stop = .time, .frames = 30 },
    // c-sp says it's done after 40 frames, apparently counted from when it turns the LCD on. It
    // has the LCD off for a bit before that, so by our count it's done after 42.
    .{ .dir = "mbc3-tester", .check = .screenshot, .stop = .time, .frames = 60 },
    .{ .dir = "windesync", .check = .screenshot, .stop = .time, .frames = 30 },
    .{ .dir = "gez-test-roms", .check = .gez, .stop = .breakpoint, .frames = 30 * FramesPerSecond },
};

/// The suite a ROM belongs to, from the directories in its path,
/// and the path from the suite's directory on, e.g. "blargg/halt_bug.gb"
pub fn suiteOf(path: []const u8) ?struct { Suite, []const u8 } {
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |dir| {
        for (suites) |suite| {
            if (std.mem.eql(u8, dir, suite.dir)) {
                const start = @intFromPtr(dir.ptr) - @intFromPtr(path.ptr);
                return .{ suite, path[start..] };
            }
        }
    }
    return null;
}

pub const Verdict = enum { passed, failed, timed_out };

pub const Result = struct {
    verdict: Verdict,
    /// what the ROM said, or what was wrong
    message: []u8,
    /// emulated frames after the bootrom
    frames: usize,

    pub fn deinit(self: Result, allocator: Allocator) void {
        allocator.free(self.message);
    }
};

pub const Options = struct {
    bootrom: gb.Bootrom = gb.bootrom.default,
    skip_bootrom: bool = false,
    /// instead of the suite's
    frames: ?u32 = null,
    /// where to write our screen, as <path from the suite on>.png, when it doesn't match
    actual_dir: ?[]const u8 = null,
    /// print serial output as it comes in
    echo_serial: bool = false,
};

const Screen = gb.Screen;

pub fn run(allocator: Allocator, io: Io, rom_path: []const u8, options: Options) !Result {
    const suite, const name = suiteOf(rom_path) orelse return error.UnknownSuite;

    const rom = try Io.Dir.cwd().readFileAlloc(io, rom_path, allocator, .unlimited);
    defer allocator.free(rom);
    std.log.debug("loaded {} bytes from {s}", .{ rom.len, rom_path });
    var cart = try Cart.init(allocator, rom);
    defer cart.deinit();

    const expected = try loadExpectedScreen(allocator, io, rom_path);
    defer if (expected) |screen| allocator.destroy(screen);
    const check: Check = if (expected != null) .screenshot else suite.check;

    const gameboy = try allocator.create(Gameboy);
    defer allocator.destroy(gameboy);
    try gameboy.init(allocator);
    defer gameboy.deinit();
    try gameboy.insertCart(&cart);
    try gameboy.powerOn(.{ .bootrom = options.bootrom, .skip_bootrom = options.skip_bootrom });

    var serial: std.ArrayList(u8) = .empty;
    defer serial.deinit(allocator);

    // the time limits start once the bootrom has unmapped itself
    var boot_frames: usize = 0;
    while (gameboy.mmu.mem[IO.BANK] == 0) : (boot_frames += 1) {
        if (boot_frames == 10 * FramesPerSecond) {
            return .{ .verdict = .timed_out, .frames = 0, .message = try std.fmt.allocPrint(
                allocator,
                "still in the bootrom after {} frames, PC=0x{X:0>4}",
                .{ boot_frames, gameboy.cpu.reg.pc },
            ) };
        }
        _ = runFrame(gameboy, false);
    }
    gameboy.cpu.breakpoint = false;

    const frames = options.frames orelse suite.frames;
    var frame: usize = 0;
    while (frame < frames) : (frame += 1) {
        const at_breakpoint = runFrame(gameboy, suite.stop == .breakpoint);

        const new_serial = gameboy.serialOutput();
        if (options.echo_serial) std.debug.print("{s}", .{new_serial});
        try serial.appendSlice(allocator, new_serial);
        gameboy.clearSerial();

        const done = switch (suite.stop) {
            .breakpoint => at_breakpoint,
            .result => resultReady(check, gameboy, &cart, serial.items),
            .time => false,
        };
        if (done) break;
    } else if (suite.stop != .time) {
        return .{ .verdict = .timed_out, .frames = frame, .message = try std.fmt.allocPrint(allocator, "{s} after {} frames, PC=0x{X:0>4}{s}{s}", .{
            if (suite.stop == .breakpoint) "no LD B,B" else "no result",
            frame,
            gameboy.cpu.reg.pc,
            if (serial.items.len > 0) ", serial so far:\n" else "",
            serial.items,
        }) };
    }

    if (check == .screenshot and expected == null) {
        return .{ .verdict = .failed, .frames = frame, .message = try std.fmt.allocPrint(allocator, "no expected screen, {s}.png is missing", .{std.fs.path.stem(rom_path)}) };
    }
    var result = try switch (check) {
        .blargg => blargg(allocator, &cart, serial.items, options.echo_serial),
        .fibonacci => fibonacci(allocator, gameboy),
        .age => age(allocator, gameboy),
        .gbmicrotest => gbmicrotest(allocator, gameboy),
        .gez => gez(allocator, gameboy),
        .screenshot => compareScreen(allocator, io, gameboy, expected.?, name, options.actual_dir),
    };
    result.frames = frame;
    return result;
}

/// Runs a frame's worth of ticks, or until `LD B,B` when `stop_at_breakpoint`.
/// Returns whether it stopped at one.
fn runFrame(gameboy: *Gameboy, stop_at_breakpoint: bool) bool {
    var ticks: usize = 0;
    while (ticks < Ppu.TicksPerFrame) {
        ticks += gameboy.step();
        if (stop_at_breakpoint and gameboy.cpu.breakpoint) return true;
    }
    return false;
}

fn resultReady(check: Check, gameboy: *Gameboy, cart: *const Cart, serial: []const u8) bool {
    return switch (check) {
        .blargg => blarggReport(cart, serial) != null,
        .gbmicrotest => switch (gameboy.mmu.read(0xFF82)) {
            0x01, 0xFF => true,
            else => false,
        },
        .fibonacci, .age, .gez, .screenshot => unreachable, // these stop at a breakpoint or after a time
    };
}

const BlarggReport = struct { status: u8, text: []const u8, from_serial: bool };

fn blarggReport(cart: *const Cart, serial: []const u8) ?BlarggReport {
    const ram = cart.ram;
    if (ram.len > 4 and std.mem.eql(u8, ram[1..4], &.{ 0xDE, 0xB0, 0x61 }) and ram[0] != 0x80) {
        return .{ .status = ram[0], .text = std.mem.sliceTo(ram[4..], 0), .from_serial = false };
    }
    // no cart RAM, the text ends with "Passed" or "Failed" and the rest of the line
    if (!std.mem.endsWith(u8, serial, "\n")) return null;
    if (std.mem.indexOf(u8, serial, "Failed") != null) return .{ .status = 1, .text = serial, .from_serial = true };
    if (std.mem.indexOf(u8, serial, "Passed") != null) return .{ .status = 0, .text = serial, .from_serial = true };
    return null;
}

fn blargg(allocator: Allocator, cart: *const Cart, serial: []const u8, echoed_serial: bool) !Result {
    const report = blarggReport(cart, serial).?;
    // no need to say it twice
    const text = if (report.from_serial and echoed_serial) "" else std.mem.trim(u8, report.text, "\n");
    return .{
        .verdict = if (report.status == 0) .passed else .failed,
        .frames = 0,
        .message = try allocator.dupe(u8, text),
    };
}

fn fibonacci(allocator: Allocator, gameboy: *Gameboy) !Result {
    const reg = &gameboy.cpu.reg;
    const got = [_]u8{ reg.read(.B), reg.read(.C), reg.read(.D), reg.read(.E), reg.read(.H), reg.read(.L) };
    const passed = std.mem.eql(u8, &got, &.{ 3, 5, 8, 13, 21, 34 });
    const reported_failure = std.mem.allEqual(u8, &got, 0x42);
    return .{
        .verdict = if (passed) .passed else .failed,
        .frames = 0,
        .message = try std.fmt.allocPrint(allocator, "B={} C={} D={} E={} H={} L={}{s}", .{
            got[0],                                                                         got[1], got[2], got[3], got[4], got[5],
            if (reported_failure) " (0x42 everywhere, the ROM reported a failure)" else "",
        }),
    };
}

/// AGE prints what it measured from the 3rd line of the BG map down: "0", the offset of the row,
/// a space, then 8 bytes in hex, wrong ones in inverse video. Its font is ASCII from 32, and the
/// inverse characters are 64 tiles on.
/// https://github.com/c-sp/age-test-roms/blob/master/src/_include/test-setup.inc
fn age(allocator: Allocator, gameboy: *Gameboy) !Result {
    // the other registers are whatever printing the screen left in them
    if (gameboy.cpu.reg.read(.B) != 0) return fibonacci(allocator, gameboy);

    var message: std.Io.Writer.Allocating = .init(allocator);
    errdefer message.deinit();
    const w = &message.writer;
    try w.writeAll("B=0, the ROM reported a failure. What it measured, wrong bytes in brackets:");

    // straight from VRAM, the LCD's on
    const map = gameboy.mmu.mem[0x9800..][0 .. 32 * 18];
    for (2..18) |line| {
        const row = map[line * 32 ..][0..20];
        if (row[0] != '0' - 32) break;
        try w.print("\n  {c}{c}:", .{ ageChar(row[1]), ageChar(row[2]) });
        for (0..8) |i| {
            const byte = row[4 + i * 2 ..][0..2];
            const wrong = byte[0] & 0x40 != 0;
            try w.print(" {s}{c}{c}{s}", .{ if (wrong) "[" else "", ageChar(byte[0]), ageChar(byte[1]), if (wrong) "]" else "" });
        }
    }
    return .{ .verdict = .failed, .frames = 0, .message = try message.toOwnedSlice() };
}

fn ageChar(tile: u8) u8 {
    return (tile & 0x3F) + 32;
}

/// The ROMs in gez-test-roms number their checks from 1, in the order they run
fn gez(allocator: Allocator, gameboy: *Gameboy) !Result {
    const reg = &gameboy.cpu.reg;
    if (reg.read(.B) != 0x42 or reg.read(.C) != 0x42 or reg.read(.L) != 0x42) return fibonacci(allocator, gameboy);
    return .{ .verdict = .failed, .frames = 0, .message = try std.fmt.allocPrint(
        allocator,
        "check {} read 0x{X:0>2}, expected 0x{X:0>2}",
        .{ reg.read(.D), reg.read(.E), reg.read(.H) },
    ) };
}

fn gbmicrotest(allocator: Allocator, gameboy: *Gameboy) !Result {
    const actual = gameboy.mmu.read(0xFF80);
    const expected = gameboy.mmu.read(0xFF81);
    return .{
        .verdict = if (gameboy.mmu.read(0xFF82) == 0x01) .passed else .failed,
        .frames = 0,
        // only 0xFF82 is reliable, a few tests don't set these
        .message = try std.fmt.allocPrint(allocator, "got 0x{X:0>2}, expected 0x{X:0>2}", .{ actual, expected }),
    };
}

/// The screen in `<rom>.png` if there is one. They use 0x000000, 0x555555, 0xAAAAAA, 0xFFFFFF for the 4 shades.
fn loadExpectedScreen(allocator: Allocator, io: Io, rom_path: []const u8) !?*Screen {
    const ext = std.fs.path.extension(rom_path);
    const png_path = try std.mem.concat(allocator, u8, &.{ rom_path[0 .. rom_path.len - ext.len], ".png" });
    defer allocator.free(png_path);
    const data = Io.Dir.cwd().readFileAlloc(io, png_path, allocator, .unlimited) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    defer allocator.free(data);

    const image = try png.decode(allocator, data);
    defer image.deinit(allocator);
    if (image.width != Ppu.ScreenWidth or image.height != Ppu.ScreenHeight) return error.NotAScreenshot;

    const screen = try allocator.create(Screen);
    errdefer allocator.destroy(screen);
    for (screen, 0..) |*row, y| {
        for (row, 0..) |*shade, x| {
            const c = image.at(x, y);
            if (c.r != c.g or c.g != c.b) return error.NotAScreenshot;
            shade.* = switch (c.r) {
                0xFF => .white,
                0xAA => .light,
                0x55 => .dark,
                0x00 => .black,
                else => return error.NotAScreenshot,
            };
        }
    }
    return screen;
}

fn compareScreen(allocator: Allocator, io: Io, gameboy: *Gameboy, expected: *const Screen, name: []const u8, actual_dir: ?[]const u8) !Result {
    const actual = &gameboy.ppu.framebuffer;
    var different: usize = 0;
    var first: ?struct { x: usize, y: usize } = null;
    for (actual, expected, 0..) |actual_row, expected_row, y| {
        for (actual_row, expected_row, 0..) |a, e, x| {
            if (a == e) continue;
            different += 1;
            if (first == null) first = .{ .x = x, .y = y };
        }
    }
    const at = first orelse return .{ .verdict = .passed, .frames = 0, .message = try allocator.dupe(u8, "the screen matches") };

    var saved: []const u8 = "";
    defer if (saved.len > 0) allocator.free(saved);
    if (actual_dir) |dir| {
        saved = try saveScreen(allocator, io, actual, dir, name);
    }
    return .{ .verdict = .failed, .frames = 0, .message = try std.fmt.allocPrint(
        allocator,
        "{} of {} pixels are wrong, the first at x={} y={} is {t} instead of {t}{s}{s}",
        .{
            different,                                        Ppu.ScreenWidth * @as(usize, Ppu.ScreenHeight),
            at.x,                                             at.y,
            actual[at.y][at.x],                               expected[at.y][at.x],
            if (saved.len > 0) ", our screen is in " else "", saved,
        },
    ) };
}

/// Writes the screen to <dir>/<name>.png, returns the path
fn saveScreen(allocator: Allocator, io: Io, screen: *const Screen, dir: []const u8, name: []const u8) ![]u8 {
    var gray: [Ppu.ScreenHeight * @as(usize, Ppu.ScreenWidth)]u8 = undefined;
    for (screen, 0..) |row, y| {
        for (row, 0..) |shade, x| {
            gray[y * Ppu.ScreenWidth + x] = switch (shade) {
                .white => 0xFF,
                .light => 0xAA,
                .dark => 0x55,
                .black => 0x00,
            };
        }
    }
    const encoded = try png.encodeGray(allocator, Ppu.ScreenWidth, Ppu.ScreenHeight, &gray);
    defer allocator.free(encoded);

    const ext = std.fs.path.extension(name);
    const path = try std.mem.concat(allocator, u8, &.{ dir, "/", name[0 .. name.len - ext.len], ".png" });
    errdefer allocator.free(path);
    if (std.fs.path.dirname(path)) |parent| try Io.Dir.cwd().createDirPath(io, parent);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = encoded });
    return path;
}

/// For `zig build test-roms`: a ROM in roms/test that doesn't pass is a failed test,
/// and one in a cart we can't emulate yet is skipped.
pub fn expectPass(rom: []const u8) !void {
    const result = try runForTest(rom);
    defer result.deinit(std.testing.allocator);

    switch (result.verdict) {
        .passed => {},
        .failed => {
            std.debug.print("{s}\n", .{result.message});
            return error.TestRomFailed;
        },
        .timed_out => {
            std.debug.print("{s}\n", .{result.message});
            return error.TestRomTimedOut;
        },
    }
}

/// For a ROM in roms/test/known-failures.zon: it's skipped while it fails, so only a regression
/// fails the suite, and it fails once it passes, to come off the list
pub fn expectKnownFailure(rom: []const u8) !void {
    const result = try runForTest(rom);
    defer result.deinit(std.testing.allocator);

    if (result.verdict != .passed) return error.SkipZigTest;
    std.debug.print("{s} passes now, take it off roms/test/known-failures.zon\n", .{rom});
    return error.KnownFailurePasses;
}

fn runForTest(rom: []const u8) !Result {
    const build_options = @import("build_options");
    const allocator = std.testing.allocator;
    const path = try std.fs.path.join(allocator, &.{ build_options.roms_dir, rom });
    defer allocator.free(path);

    return run(allocator, std.testing.io, path, .{
        .skip_bootrom = build_options.skip_bootrom,
        .actual_dir = build_options.actual_dir,
    }) catch |err| switch (err) {
        error.UnsupportedCartridge => error.SkipZigTest,
        else => err,
    };
}

test "suites are found from the ROM's path" {
    const suite, const name = suiteOf("roms/test/mooneye-test-suite/acceptance/timer/tim00.gb").?;
    try std.testing.expectEqualStrings("mooneye-test-suite", suite.dir);
    try std.testing.expectEqualStrings("mooneye-test-suite/acceptance/timer/tim00.gb", name);
    try std.testing.expectEqual(null, suiteOf("roms/tetris.gb"));
}

test {
    _ = png;
}
