//! gez on the desktop, started from the command line

const std = @import("std");
const frontend = @import("frontend");

const build_options = @import("build_options");
const cli = @import("cli.zig");
const Appearance = @import("appearance.zig").Appearance;
const dirs = @import("dirs.zig");

const log = std.log.scoped(.gez);

pub const std_options: std.Options = .{
    .log_level = .debug,
    .logFn = frontend.log,
};

test {
    _ = cli;
    _ = @import("appearance.zig");
    _ = @import("dbus.zig");
    _ = dirs;
}

/// Exits with 1 for a mistake on the command line, or when the ROM can't be loaded
pub fn main(init: std.process.Init) anyerror!u8 {
    // In debug builds this is a DebugAllocator with leak checks
    const gpa = init.gpa;
    const io = init.io;

    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var stderr_buffer: [1024]u8 = undefined;
    var stderr = std.Io.File.stderr().writer(io, &stderr_buffer);
    const parsed = cli.parse(gpa, args[1..], &stderr.interface) catch |err| switch (err) {
        error.InvalidArguments => {
            try stderr.interface.flush();
            return 1;
        },
        else => |e| return e,
    };

    // until the config says otherwise
    frontend.log_level = parsed.log_level orelse .warn;

    var stdout_buffer: [1024]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(io, &stdout_buffer);
    switch (parsed.action) {
        .load => |options| return run(gpa, io, init.environ_map, parsed, options),
        .version => try stdout.interface.print("gez {s}\n", .{build_options.version}),
        .help => |command| try cli.printHelp(&stdout.interface, command),
    }
    try stdout.interface.flush();
    return 0;
}

fn run(gpa: std.mem.Allocator, io: std.Io, environ: *const std.process.Environ.Map, args: cli.Args, options: cli.Load) !u8 {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const config_path = args.config orelse try dirs.file(arena, environ, .config, "config.zon");
    const state_path = try dirs.file(arena, environ, .state, "state.zon");
    if (config_path == null) log.warn("there's no home directory for the config and state, gez goes with its defaults", .{});

    // the ROM picker starts out next to gez itself, and its resources are there too
    const exe_dir = std.process.executableDirPathAlloc(io, arena) catch try arena.dupe(u8, ".");

    const app = try gpa.create(frontend.App);
    defer gpa.destroy(app);
    app.init(gpa, io, .{
        .config_path = config_path,
        .config_required = args.config != null,
        .state_path = state_path,
        .start_directory = exe_dir,
        .resources_dir = try dirs.resources(arena, exe_dir),
        .rom = options.rom,
        .bootrom = options.bootrom,
        .skip_bootrom = options.skip_bootrom,
        .fixed = args.fixed,
        .log_level = args.log_level,
        .renderer = args.renderer,
    }) catch |err| switch (err) {
        error.StartFailed => return 1,
        else => |e| return e,
    };
    defer app.deinit();

    // for the System theme, light or dark as the desktop is
    var appearance: Appearance = .open(io, environ);
    defer appearance.close();

    while (app.frame(.{ .prefers_dark = appearance.prefersDark() })) {}
    return 0;
}
