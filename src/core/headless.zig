// Headless runner. Runs a ROM without a window.
//
// ROMs from one of the suites in roms/test get a verdict from the emulator's state
// with an exit code: 0 = passed, 1 = failed, 2 = timed out
// Serial port output is printed to debug.

const std = @import("std");

const gb = @import("gez.zig");
const testrom = @import("testrom.zig");
const build_options = @import("build_options");

const DefaultMaxFrames = 120 * testrom.FramesPerSecond;

pub fn main(init: std.process.Init) anyerror!u8 {
    const allocator = init.gpa;
    const io = init.io;

    const args = try init.minimal.args.toSlice(init.arena.allocator());

    var filename: ?[]const u8 = null;
    // test ROMs start as the DMG's bootrom would leave them, like `zig build test-roms`, unless
    // they're given a bootrom to run
    var skip_bootrom: ?bool = null;
    var bootrom: gb.Bootrom = gb.bootrom.default;
    var max_frames: ?u32 = null;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--skip-bootrom")) {
            skip_bootrom = true;
        } else if (std.mem.eql(u8, arg, "--bootrom") and i + 1 < args.len) {
            i += 1;
            var buffer: [@sizeOf(gb.Bootrom) + 1]u8 = undefined;
            bootrom = try gb.bootrom.from(try std.Io.Dir.cwd().readFile(io, args[i], &buffer));
            skip_bootrom = skip_bootrom orelse false;
        } else if (std.mem.eql(u8, arg, "--frames") and i + 1 < args.len) {
            i += 1;
            max_frames = try std.fmt.parseInt(u32, args[i], 10);
        } else {
            filename = arg;
        }
    }

    const path = filename orelse {
        std.debug.print("usage: gez-headless [--bootrom FILE] [--skip-bootrom] [--frames N] rom\n", .{});
        return error.MissingArgument;
    };

    if (testrom.suiteOf(path) == null) {
        try runPlain(allocator, io, path, .{ .bootrom = bootrom, .skip_bootrom = skip_bootrom orelse false }, max_frames orelse DefaultMaxFrames);
        return 0;
    }

    const result = try testrom.run(allocator, io, path, .{
        .bootrom = bootrom,
        .skip_bootrom = skip_bootrom orelse true,
        .frames = max_frames,
        .actual_dir = build_options.actual_dir,
        .echo_serial = true,
    });
    defer result.deinit(allocator);

    if (result.message.len > 0) std.debug.print("\n{s}\n", .{result.message});
    std.debug.print("[gez-headless] {t} after {} frames (~{}s emulated)\n", .{
        result.verdict, result.frames, result.frames / testrom.FramesPerSecond,
    });
    return switch (result.verdict) {
        .passed => 0,
        .failed => 1,
        .timed_out => 2,
    };
}

fn runPlain(allocator: std.mem.Allocator, io: std.Io, path: []const u8, options: gb.Gameboy.Options, frames: u32) !void {
    const rom_buffer = try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .unlimited);
    defer allocator.free(rom_buffer);
    std.log.debug("loaded {} bytes from {s}", .{ rom_buffer.len, path });

    // the cart keeps its own copy of the ROM
    var cart = try gb.Cart.init(allocator, rom_buffer);
    defer cart.deinit();

    const gameboy = try allocator.create(gb.Gameboy);
    defer allocator.destroy(gameboy);
    try gameboy.init(allocator);
    defer gameboy.deinit();
    try gameboy.insertCart(&cart);
    try gameboy.powerOn(options);

    for (0..frames) |_| {
        gameboy.tickOneFrame();
        std.debug.print("{s}", .{gameboy.serialOutput()});
        gameboy.clearSerial();
    }
    std.debug.print("\n[gez-headless] ran {} frames, PC=0x{X:0>4}\n", .{ frames, gameboy.cpu.reg.pc });
}
