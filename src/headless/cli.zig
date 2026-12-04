//! The command line: `gez-headless [OPTIONS] ROM`
//! https://github.com/Hejsil/zig-clap

const std = @import("std");
const clap = @import("clap");

const testrom = @import("testrom.zig");

pub const Action = union(enum) {
    run: Run,
    help,
};

pub const Run = struct {
    rom: []const u8,
    bootrom: ?[]const u8 = null,
    skip_bootrom: bool = false,
    frames: ?u32 = null,
};

/// For a ROM that isn't a test ROM, without --frames
pub const default_frames = 120 * testrom.FramesPerSecond;

const params = clap.parseParamsComptime(
    \\-h, --help              Show this help.
    \\    --bootrom <file>    Run this bootrom at power on, instead of the built-in one.
    \\    --skip-bootrom      Start the ROM straight away, with the registers as the bootrom leaves them.
    \\    --frames <count>    How many frames to run for, or a test ROM's time limit.
    \\<rom>...
    \\
);

/// Values are all taken as strings, and checked here so the errors can say which option it was
const parsers = .{
    .rom = clap.parsers.string,
    .file = clap.parsers.string,
    .count = clap.parsers.string,
};

pub const Error = error{ InvalidArguments, OutOfMemory };

/// `args` without the program's name. What's wrong with them goes to `err`.
pub fn parse(gpa: std.mem.Allocator, args: []const []const u8, err: *std.Io.Writer) Error!Action {
    var iter: clap.args.SliceIterator = .{ .args = args };
    var diag: clap.Diagnostic = .{};
    var res = clap.parseEx(clap.Help, &params, parsers, &iter, .{
        .allocator = gpa,
        .diagnostic = &diag,
    }) catch |e| return reportClap(err, diag, e);
    defer res.deinit();

    if (res.args.help != 0) return .help;
    const roms = res.positionals[0];
    if (roms.len == 0) return invalid(err, "no ROM to run", .{});
    if (roms.len > 1) return invalid(err, "one ROM at a time", .{});
    return .{ .run = .{
        .rom = roms[0],
        .bootrom = res.args.bootrom,
        .skip_bootrom = res.args.@"skip-bootrom" != 0,
        .frames = try parseFrames(res.args.frames, err),
    } };
}

fn parseFrames(count: ?[]const u8, err: *std.Io.Writer) error{InvalidArguments}!?u32 {
    const given = count orelse return null;
    return std.fmt.parseInt(u32, given, 10) catch
        invalid(err, "--frames: '{s}' isn't a number of frames", .{given});
}

/// Says what's wrong, and where to look
fn invalid(out: *std.Io.Writer, comptime format: []const u8, args: anytype) error{InvalidArguments} {
    out.print("gez-headless: " ++ format ++ "\nSee gez-headless --help\n", args) catch {};
    return error.InvalidArguments;
}

fn reportClap(out: *std.Io.Writer, diag: clap.Diagnostic, e: anyerror) Error {
    if (e == error.OutOfMemory) return error.OutOfMemory;
    out.writeAll("gez-headless: ") catch {};
    diag.report(out, e) catch {};
    out.writeAll("See gez-headless --help\n") catch {};
    return error.InvalidArguments;
}

pub fn printHelp(out: *std.Io.Writer) !void {
    try out.writeAll(std.fmt.comptimePrint(
        \\Usage: gez-headless [OPTIONS] ROM
        \\
        \\Runs a ROM without a window, printing what it sends over the serial port.
        \\
        \\A test ROM, one in a suite's directory like roms/test/blargg, runs until it reports a result
        \\and the exit code says what it was: 0 passed, 1 failed, 2 timed out. It starts as the DMG's
        \\bootrom would leave it, unless it's given a bootrom to run.
        \\
        \\Any other ROM runs for {} frames.
        \\
        \\Options:
        \\
    , .{default_frames}));
    // the ROM's in the usage, clap only gets the options
    try clap.help(out, clap.Help, params[0 .. params.len - 1], .{
        .description_on_new_line = false,
        .description_indent = 4,
        .spacing_between_parameters = 0,
    });
}

const testing = std.testing;

fn testParse(args: []const []const u8) !Action {
    var buf: [256]u8 = undefined;
    var err: std.Io.Writer = .fixed(&buf);
    return parse(testing.allocator, args, &err);
}

/// Parsing `args` fails, saying `message`
fn expectInvalid(args: []const []const u8, message: []const u8) !void {
    var buf: [256]u8 = undefined;
    var err: std.Io.Writer = .fixed(&buf);
    try testing.expectError(error.InvalidArguments, parse(testing.allocator, args, &err));
    try testing.expectEqualStrings(message, err.buffered());
}

test "a ROM, with the options before or after it" {
    const plain = (try testParse(&.{"halt_bug.gb"})).run;
    try testing.expectEqualStrings("halt_bug.gb", plain.rom);
    try testing.expectEqual(null, plain.bootrom);
    try testing.expect(!plain.skip_bootrom);
    try testing.expectEqual(null, plain.frames);

    const before = (try testParse(&.{ "--bootrom", "dmg_boot.bin", "--skip-bootrom", "halt_bug.gb" })).run;
    try testing.expectEqualStrings("halt_bug.gb", before.rom);
    try testing.expectEqualStrings("dmg_boot.bin", before.bootrom.?);
    try testing.expect(before.skip_bootrom);

    const after = (try testParse(&.{ "halt_bug.gb", "--bootrom=dmg_boot.bin", "--frames", "60" })).run;
    try testing.expectEqualStrings("halt_bug.gb", after.rom);
    try testing.expectEqualStrings("dmg_boot.bin", after.bootrom.?);
    try testing.expectEqual(60, after.frames);
}

test "--frames is a number of frames" {
    try testing.expectEqual(7200, (try testParse(&.{ "--frames=7200", "halt_bug.gb" })).run.frames);
    try expectInvalid(&.{ "--frames=2m", "halt_bug.gb" }, "gez-headless: --frames: '2m' isn't a number of frames\nSee gez-headless --help\n");
    try expectInvalid(&.{ "--frames", "-1", "halt_bug.gb" }, "gez-headless: --frames: '-1' isn't a number of frames\nSee gez-headless --help\n");
}

test "--help needs no ROM" {
    try testing.expectEqual(Action.help, try testParse(&.{"--help"}));
    try testing.expectEqual(Action.help, try testParse(&.{ "halt_bug.gb", "-h" }));
}

test "mistakes say what's wrong" {
    try expectInvalid(&.{}, "gez-headless: no ROM to run\nSee gez-headless --help\n");
    try expectInvalid(&.{"--skip-bootrom"}, "gez-headless: no ROM to run\nSee gez-headless --help\n");
    try expectInvalid(&.{ "--skip", "a.gb" }, "gez-headless: Invalid argument '--skip'\nSee gez-headless --help\n");
    try expectInvalid(&.{ "a.gb", "--bootrom" }, "gez-headless: The argument '--bootrom' requires a value but none was supplied\nSee gez-headless --help\n");
    try expectInvalid(&.{ "a.gb", "b.gb" }, "gez-headless: one ROM at a time\nSee gez-headless --help\n");
}
