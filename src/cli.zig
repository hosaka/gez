//! The command line: `gez [OPTIONS] COMMAND [COMMAND OPTIONS]`, and `gez ROM` is short for
//! `gez load ROM`. https://github.com/Hejsil/zig-clap

const std = @import("std");
const clap = @import("clap");

const Backend = @import("./render.zig").Backend;

pub const Command = enum { load, version };

/// What the command line asks for
pub const Args = struct {
    renderer: Backend = .raylib,
    action: Action,
};

pub const Action = union(enum) {
    /// run a ROM
    load: Load,
    /// print gez's version
    version,
    /// print the help for gez, or for one of its commands
    help: ?Command,
};

pub const Load = struct {
    rom: []const u8,
    skip_bootrom: bool = false,
};

const main_params = clap.parseParamsComptime(
    \\-h, --help                 Show this help, or command help with gez COMMAND --help.
    \\    --version              Print gez version.
    \\    --renderer <renderer>  What draws the screen, raylib by default. This gez has
++ " " ++ renderer_names ++ ".\n" ++
    \\<command>
    \\
);

/// The renderers this gez has, for the help and errors
const renderer_names = names: {
    var list: []const u8 = "";
    for (std.enums.values(Backend)) |backend| {
        if (backend.builtIn()) list = list ++ (if (list.len == 0) "" else ", ") ++ @tagName(backend);
    }
    break :names list;
};

const load_params = clap.parseParamsComptime(
    \\-h, --help          Show this help.
    \\    --skip-bootrom  Start the ROM straight away, with the registers as the bootrom leaves them.
    \\<rom>...
    \\
);

const version_params = clap.parseParamsComptime(
    \\-h, --help  Show this help.
    \\
);

/// Values are all taken as strings, and checked here so the errors can say which option it was
const parsers = .{ .command = clap.parsers.string, .rom = clap.parsers.string, .renderer = clap.parsers.string };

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
    const first = res.positionals[0] orelse return invalid(err, "it needs a command or a ROM", .{});
    const command = std.meta.stringToEnum(Command, first) orelse
        return .{ .renderer = renderer, .action = try parseLoad(gpa, &iter, first, err) };
    return .{ .renderer = renderer, .action = switch (command) {
        .load => try parseLoad(gpa, &iter, null, err),
        .version => try parseVersion(gpa, &iter, err),
    } };
}

fn parseRenderer(name: ?[]const u8, err: *std.Io.Writer) error{InvalidArguments}!Backend {
    const given = name orelse return .raylib;
    const backend = std.meta.stringToEnum(Backend, given) orelse
        return invalid(err, "--renderer: no renderer called '{s}', this gez has " ++ renderer_names, .{given});
    if (!backend.builtIn()) return invalid(err, "--renderer: this gez was built without {s}", .{given});
    return backend;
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
        .rom = rom orelse if (roms.len == 1) roms[0] else return invalid(err, "loading needs a ROM", .{}),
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
            \\Usage: gez [OPTIONS] COMMAND [COMMAND OPTIONS]
            \\       gez [OPTIONS] ROM [LOAD OPTIONS]     the same as gez load ROM
            \\
            \\Commands:
            \\    load       Run a ROM
            \\    version    Print version
            \\
            \\Options:
            \\
        );
        return clap.help(out, clap.Help, main_params[0 .. main_params.len - 1], options);
    }) {
        .load => {
            try out.writeAll("Usage: gez [OPTIONS] load [LOAD OPTIONS] ROM\n\nRuns a ROM.\n\nLoad options:\n");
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
    try testing.expectEqualStrings("tetris.gb", short.action.load.rom);
    try testing.expect(!short.action.load.skip_bootrom);

    const long = try testParse(&.{ "load", "--skip-bootrom", "tetris.gb" });
    try testing.expectEqualStrings("tetris.gb", long.action.load.rom);
    try testing.expect(long.action.load.skip_bootrom);

    try testing.expect((try testParse(&.{ "tetris.gb", "--skip-bootrom" })).action.load.skip_bootrom);
}

test "gez version and gez --version, and the help" {
    try testing.expectEqual(Action.version, (try testParse(&.{"version"})).action);
    try testing.expectEqual(Action.version, (try testParse(&.{"--version"})).action);
    try testing.expectEqual(Action{ .help = null }, (try testParse(&.{"--help"})).action);
    try testing.expectEqual(Action{ .help = .load }, (try testParse(&.{ "load", "-h" })).action);
}

test "--renderer picks one of the renderers this gez has" {
    try testing.expectEqual(.raylib, (try testParse(&.{"tetris.gb"})).renderer);
    try testing.expectEqual(.raylib, (try testParse(&.{ "--renderer=raylib", "tetris.gb" })).renderer);
    try testing.expectEqual(.raylib, (try testParse(&.{ "--renderer", "raylib", "load", "tetris.gb" })).renderer);
    try expectInvalid(&.{ "--renderer=sdl", "tetris.gb" }, "gez: --renderer: no renderer called 'sdl', this gez has raylib\nSee gez --help\n");
}

test "mistakes say what's wrong" {
    try expectInvalid(&.{}, "gez: it needs a command or a ROM\nSee gez --help\n");
    try expectInvalid(&.{"load"}, "gez: loading needs a ROM\nSee gez --help\n");
    try expectInvalid(&.{ "a.gb", "b.gb" }, "gez: one ROM at a time\nSee gez --help\n");
    try expectInvalid(&.{ "--skip", "a.gb" }, "gez: Invalid argument '--skip'\nSee gez --help\n");
    try expectInvalid(&.{ "version", "a.gb" }, "gez: Invalid argument 'a.gb'\nSee gez --help\n");
}
