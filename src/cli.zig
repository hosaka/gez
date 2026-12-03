//! The command line: `gez [OPTIONS] COMMAND [COMMAND OPTIONS]`, and `gez ROM` is short for
//! `gez load ROM`. With no command it's `gez load`, the window with nothing in the cartridge slot.
//! https://github.com/Hejsil/zig-clap

const std = @import("std");
const clap = @import("clap");

const Backend = @import("./render.zig").Backend;
const Bug = @import("./gameboy.zig").Bug;

pub const Command = enum { load, version };

/// What the command line asks for. What it leaves out is the config's.
pub const Args = struct {
    config: ?[]const u8 = null,
    renderer: ?Backend = null,
    fixed: std.EnumSet(Bug) = .empty,
    log_level: ?std.log.Level = null,
    action: Action,
};

pub const Action = union(enum) {
    /// open the window, with a ROM if there is one
    load: Load,
    /// print gez's version
    version,
    /// print the help for gez, or for one of its commands
    help: ?Command,
};

pub const Load = struct {
    /// without one the cartridge slot's empty and the console's switched off
    rom: ?[]const u8 = null,
    bootrom: ?[]const u8 = null,
    skip_bootrom: bool = false,
};

const main_params = clap.parseParamsComptime(
    \\-h, --help                 Show this help, or command help with gez COMMAND --help.
    \\    --version              Print gez version.
    \\    --config <file>        Use this config file instead of the one in config directory.
    \\    --renderer <renderer>  What draws the screen, raylib by default. This gez has
++ " " ++ renderer_names ++ ".\n" ++
    \\    --fix <bug>...         Leave out one of the DMG bugs, see below. Multiple flags can be passed.
    \\    --log <level>          Log verbosity, warn by default. From least to most:
++ " " ++ level_names ++ ".\n" ++
    \\<command>
    \\
);

/// For the help and errors
const renderer_names = names(Backend, Backend.builtIn);
const bug_names = names(Bug, null);
const level_names = names(std.log.Level, null);

/// The names of `E`'s values that `keep`, like "a, b and c"
fn names(comptime E: type, comptime keep: ?fn (E) bool) []const u8 {
    comptime {
        var kept: []const []const u8 = &.{};
        for (std.enums.values(E)) |value| {
            if (keep == null or keep.?(value)) kept = kept ++ .{@tagName(value)};
        }
        var list: []const u8 = "";
        for (kept, 0..) |name, i| {
            list = list ++ (if (i == 0) "" else if (i == kept.len - 1) " and " else ", ") ++ name;
        }
        return list;
    }
}

const load_params = clap.parseParamsComptime(
    \\-h, --help            Show this help.
    \\    --bootrom <file>  Run this bootrom at power on, instead of the built-in one.
    \\    --skip-bootrom    Start the ROM straight away, with the registers as the bootrom leaves them.
    \\<rom>...
    \\
);

const version_params = clap.parseParamsComptime(
    \\-h, --help  Show this help.
    \\
);

/// Values are all taken as strings, and checked here so the errors can say which option it was
const parsers = .{
    .command = clap.parsers.string,
    .rom = clap.parsers.string,
    .file = clap.parsers.string,
    .renderer = clap.parsers.string,
    .bug = clap.parsers.string,
    .level = clap.parsers.string,
};

pub const Error = error{ InvalidArguments, OutOfMemory };

/// `args` without the program's name. What's wrong with them goes to `err`.
pub fn parse(gpa: std.mem.Allocator, args: []const []const u8, err: *std.Io.Writer) Error!Args {
    var iter: clap.args.SliceIterator = .{ .args = args };
    var diag: clap.Diagnostic = .{};
    var res = clap.parseEx(clap.Help, &main_params, parsers, &iter, .{
        .allocator = gpa,
        .diagnostic = &diag,
        // it stops at the command, the arguments after it are the command's
        .terminating_positional = 0,
    }) catch |e| return reportClap(err, diag, e);
    defer res.deinit();

    if (res.args.help != 0) return .{ .action = .{ .help = null } };
    if (res.args.version != 0) return .{ .action = .version };
    const renderer = try parseRenderer(res.args.renderer, err);
    const fixed = try parseFixes(res.args.fix, err);
    const log_level = try parseLogLevel(res.args.log, err);
    const action: Action = action: {
        const first = res.positionals[0] orelse break :action .{ .load = .{} };
        const command = std.meta.stringToEnum(Command, first) orelse break :action try parseLoad(gpa, &iter, first, err);
        break :action switch (command) {
            .load => try parseLoad(gpa, &iter, null, err),
            .version => try parseVersion(gpa, &iter, err),
        };
    };
    return .{ .config = res.args.config, .renderer = renderer, .fixed = fixed, .log_level = log_level, .action = action };
}

fn parseRenderer(name: ?[]const u8, err: *std.Io.Writer) error{InvalidArguments}!?Backend {
    const given = name orelse return null;
    const backend = std.meta.stringToEnum(Backend, given) orelse
        return invalid(err, "--renderer: no renderer called '{s}', this gez has " ++ renderer_names, .{given});
    if (!backend.builtIn()) return invalid(err, "--renderer: this gez was built without {s}", .{given});
    return backend;
}

fn parseFixes(bugs: []const []const u8, err: *std.Io.Writer) error{InvalidArguments}!std.EnumSet(Bug) {
    var fixed: std.EnumSet(Bug) = .empty;
    for (bugs) |name| {
        fixed.insert(std.meta.stringToEnum(Bug, name) orelse
            return invalid(err, "--fix: no bug called '{s}', available: " ++ bug_names, .{name}));
    }
    return fixed;
}

fn parseLogLevel(name: ?[]const u8, err: *std.Io.Writer) error{InvalidArguments}!?std.log.Level {
    const given = name orelse return null;
    return std.meta.stringToEnum(std.log.Level, given) orelse
        invalid(err, "--log: no level called '{s}', available: " ++ level_names, .{given});
}

/// `rom` is from `gez ROM`, the short way of saying `gez load ROM`
fn parseLoad(gpa: std.mem.Allocator, iter: *clap.args.SliceIterator, rom: ?[]const u8, err: *std.Io.Writer) Error!Action {
    var diag: clap.Diagnostic = .{};
    var res = clap.parseEx(clap.Help, &load_params, parsers, iter, .{
        .allocator = gpa,
        .diagnostic = &diag,
    }) catch |e| return reportClap(err, diag, e);
    defer res.deinit();

    if (res.args.help != 0) return .{ .help = .load };
    const roms = res.positionals[0];
    if ((rom != null and roms.len > 0) or roms.len > 1) return invalid(err, "one ROM at a time", .{});
    return .{ .load = .{
        .rom = rom orelse if (roms.len == 1) roms[0] else null,
        .bootrom = res.args.bootrom,
        .skip_bootrom = res.args.@"skip-bootrom" != 0,
    } };
}

fn parseVersion(gpa: std.mem.Allocator, iter: *clap.args.SliceIterator, err: *std.Io.Writer) Error!Action {
    var diag: clap.Diagnostic = .{};
    var res = clap.parseEx(clap.Help, &version_params, parsers, iter, .{
        .allocator = gpa,
        .diagnostic = &diag,
    }) catch |e| return reportClap(err, diag, e);
    defer res.deinit();
    return if (res.args.help != 0) .{ .help = .version } else .version;
}

/// Says what's wrong, and where to look
fn invalid(out: *std.Io.Writer, comptime format: []const u8, args: anytype) error{InvalidArguments} {
    out.print("gez: " ++ format ++ "\nSee gez --help\n", args) catch {};
    return error.InvalidArguments;
}

fn reportClap(out: *std.Io.Writer, diag: clap.Diagnostic, e: anyerror) Error {
    if (e == error.OutOfMemory) return error.OutOfMemory;
    out.writeAll("gez: ") catch {};
    diag.report(out, e) catch {};
    out.writeAll("See gez --help\n") catch {};
    return error.InvalidArguments;
}

/// gez's help, or a command's
pub fn printHelp(out: *std.Io.Writer, command: ?Command) !void {
    const options: clap.HelpOptions = .{ .description_on_new_line = false, .description_indent = 4, .spacing_between_parameters = 0 };
    // the positionals are in the usage, clap only gets the options
    switch (command orelse {
        try out.writeAll(
            \\Usage: gez [OPTIONS] [COMMAND [COMMAND OPTIONS]]
            \\       gez [OPTIONS] ROM [LOAD OPTIONS]     the same as gez load ROM
            \\
            \\With no command it's gez load, the window with nothing in the cartridge slot.
            \\
            \\Commands:
            \\    load       Open the window, and run a ROM
            \\    version    Print version
            \\
            \\Options:
            \\
        );
        try clap.help(out, clap.Help, main_params[0 .. main_params.len - 1], options);
        try out.writeAll("\nBugs for --fix:\n");
        for (std.enums.values(Bug)) |bug| try out.print("    {s: <8}{s}\n", .{ @tagName(bug), bug.description() });
        return;
    }) {
        .load => {
            try out.writeAll("Usage: gez [OPTIONS] load [LOAD OPTIONS] [ROM]\n\nOpens the window and runs the ROM. Without one, the cartridge slot's empty.\n\nLoad options:\n");
            try clap.help(out, clap.Help, load_params[0 .. load_params.len - 1], options);
        },
        .version => {
            try out.writeAll("Usage: gez version\n\nPrints version.\n\nOptions:\n");
            try clap.help(out, clap.Help, &version_params, options);
        },
    }
}

const testing = std.testing;

fn testParse(args: []const []const u8) !Args {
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

test "gez ROM is short for gez load ROM, and the load options can go after it" {
    const short = try testParse(&.{"tetris.gb"});
    try testing.expectEqualStrings("tetris.gb", short.action.load.rom.?);
    try testing.expect(!short.action.load.skip_bootrom);

    const long = try testParse(&.{ "load", "--skip-bootrom", "tetris.gb" });
    try testing.expectEqualStrings("tetris.gb", long.action.load.rom.?);
    try testing.expect(long.action.load.skip_bootrom);

    try testing.expect((try testParse(&.{ "tetris.gb", "--skip-bootrom" })).action.load.skip_bootrom);
}

test "--bootrom names a file with the bootrom to run instead of the built-in one" {
    try testing.expectEqual(null, (try testParse(&.{"tetris.gb"})).action.load.bootrom);
    const load = (try testParse(&.{ "tetris.gb", "--bootrom", "dmg_boot.bin" })).action.load;
    try testing.expectEqualStrings("dmg_boot.bin", load.bootrom.?);
    try testing.expectEqualStrings("tetris.gb", load.rom.?);
    try testing.expectEqualStrings("dmg_boot.bin", (try testParse(&.{ "load", "--bootrom=dmg_boot.bin" })).action.load.bootrom.?);
}

test "gez version and gez --version, and the help" {
    try testing.expectEqual(Action.version, (try testParse(&.{"version"})).action);
    try testing.expectEqual(Action.version, (try testParse(&.{"--version"})).action);
    try testing.expectEqual(Action{ .help = null }, (try testParse(&.{"--help"})).action);
    try testing.expectEqual(Action{ .help = .load }, (try testParse(&.{ "load", "-h" })).action);
}

test "--renderer picks one of the renderers this gez has, without it it's the config's" {
    try testing.expectEqual(null, (try testParse(&.{"tetris.gb"})).renderer);
    try testing.expectEqual(.raylib, (try testParse(&.{ "--renderer=raylib", "tetris.gb" })).renderer);
    try testing.expectEqual(.raylib, (try testParse(&.{ "--renderer", "raylib", "load", "tetris.gb" })).renderer);
    try expectInvalid(&.{ "--renderer=sdl", "tetris.gb" }, "gez: --renderer: no renderer called 'sdl', this gez has raylib\nSee gez --help\n");
}

test "--config names a config file to use instead of gez's own" {
    try testing.expectEqual(null, (try testParse(&.{"tetris.gb"})).config);
    try testing.expectEqualStrings("mine.zon", (try testParse(&.{ "--config=mine.zon", "tetris.gb" })).config.?);
    try testing.expectEqualStrings("mine.zon", (try testParse(&.{ "--config", "mine.zon", "load" })).config.?);
}

test "--fix names the bugs to leave out" {
    try testing.expectEqual(0, (try testParse(&.{"tetris.gb"})).fixed.count());
    const fixed = (try testParse(&.{ "--fix=halt", "--fix", "oam", "tetris.gb" })).fixed;
    try testing.expect(fixed.contains(.halt) and fixed.contains(.oam));
    try expectInvalid(&.{ "--fix=stat", "tetris.gb" }, "gez: --fix: no bug called 'stat', available: halt and oam\nSee gez --help\n");
}

test "--log says how much to log, for every scope, without it it's the config's" {
    try testing.expectEqual(null, (try testParse(&.{"tetris.gb"})).log_level);
    try testing.expectEqual(.debug, (try testParse(&.{ "--log=debug", "tetris.gb" })).log_level);
    try testing.expectEqual(.err, (try testParse(&.{ "--log", "err", "load" })).log_level);
    try testing.expectEqual(.info, (try testParse(&.{ "--log", "info" })).log_level);
    try expectInvalid(&.{ "--log=trace", "tetris.gb" }, "gez: --log: no level called 'trace', available: err, warn, info and debug\nSee gez --help\n");
}

test "with no ROM it's the window with an empty cartridge slot, the options still count" {
    try testing.expectEqual(null, (try testParse(&.{})).action.load.rom);
    const load = try testParse(&.{ "--fix=halt", "load", "--skip-bootrom" });
    try testing.expectEqual(null, load.action.load.rom);
    try testing.expect(load.action.load.skip_bootrom and load.fixed.contains(.halt));
}

test "mistakes say what's wrong" {
    try expectInvalid(&.{ "a.gb", "b.gb" }, "gez: one ROM at a time\nSee gez --help\n");
    try expectInvalid(&.{ "--skip", "a.gb" }, "gez: Invalid argument '--skip'\nSee gez --help\n");
    try expectInvalid(&.{ "version", "a.gb" }, "gez: Invalid argument 'a.gb'\nSee gez --help\n");
}
