//! gez on Android, in raylib's NativeActivity. Its files are kept in the app's own storage.

const std = @import("std");
const frontend = @import("frontend");

const log = std.log.scoped(.android);

pub const std_options: std.Options = .{
    .log_level = .debug,
    .logFn = logToLogcat,
};

const LogPriority = enum(c_int) { debug = 3, info = 4, warn = 5, err = 6 };
extern fn __android_log_write(priority: LogPriority, tag: [*:0]const u8, text: [*:0]const u8) c_int;

fn logToLogcat(comptime level: std.log.Level, comptime scope: @EnumLiteral(), comptime format: []const u8, args: anytype) void {
    if (@backingInt(level) > @backingInt(frontend.log_level)) return;
    var buffer: [1024:0]u8 = undefined;
    // one that doesn't fit is cut short
    const len = if (std.fmt.bufPrint(&buffer, "(" ++ @tagName(scope) ++ "): " ++ format, args)) |message| message.len else |_| buffer.len;
    buffer[len] = 0;
    const priority: LogPriority = switch (level) {
        .err => .err,
        .warn => .warn,
        .info => .info,
        .debug => .debug,
    };
    _ = __android_log_write(priority, "gez", &buffer);
}

/// What gez needs of native_app_glue's `android_app` and the NDK's `ANativeActivity` in it, with
/// the fields before it for their layout
const AndroidApp = extern struct {
    user_data: ?*anyopaque,
    on_app_cmd: ?*const anyopaque,
    on_input_event: ?*const anyopaque,
    activity: *const extern struct {
        callbacks: ?*anyopaque,
        vm: ?*anyopaque,
        env: ?*anyopaque,
        clazz: ?*anyopaque,
        internal_data_path: [*:0]const u8,
    },
};

extern fn GetAndroidApp() *const AndroidApp;

/// raylib's Android core has a `__wrap_fopen` that reads the APK's assets, for the linker to use in
/// place of `fopen` with `--wrap=fopen`, and it calls the linker's `__real_fopen`. Zig's build has
/// no way to pass that flag, and gez reads its files itself, so this stands in for the linker's.
export fn __real_fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*std.c.FILE {
    return std.c.fopen(path, mode);
}

/// raylib's `android_main` calls it on native_app_glue's thread once the activity's started, and
/// finishes the activity when it returns
export fn main(_: c_int, _: [*]?[*:0]u8) c_int {
    run() catch |err| switch (err) {
        error.StartFailed => return 1,
        else => {
            log.err("gez can't start: {t}", .{err});
            return 1;
        },
    };
    return 0;
}

fn run() !void {
    const gpa = std.heap.c_allocator;
    var threaded: std.Io.Threaded = .init(gpa, .{});
    defer threaded.deinit();
    const io = threaded.io();

    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const files = std.mem.span(GetAndroidApp().activity.internal_data_path);
    const roms = try std.fs.path.join(arena, &.{ files, "roms" });
    try std.Io.Dir.cwd().createDirPath(io, roms);

    const app = try gpa.create(frontend.App);
    defer gpa.destroy(app);
    try app.init(gpa, io, .{
        .config_path = try std.fs.path.join(arena, &.{ files, "config.zon" }),
        .state_path = try std.fs.path.join(arena, &.{ files, "state.zon" }),
        .start_directory = roms,
        .resources_dir = try std.fs.path.join(arena, &.{ files, "resources" }),
        .picker_top = roms,
        .can_quit = false,
    });
    defer app.deinit();

    while (app.frame(.{})) {}
}
