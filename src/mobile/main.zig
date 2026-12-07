//! gez on Android, files are kept in the app's own storage.

const std = @import("std");
const frontend = @import("frontend");
const ndk = @import("ndk.zig");

const platform = @import("platform.zig");

const log = std.log.scoped(.android);

pub const std_options: std.Options = .{
    .log_level = .debug,
    .logFn = logToLogcat,
};

fn logToLogcat(comptime level: std.log.Level, comptime scope: @EnumLiteral(), comptime format: []const u8, args: anytype) void {
    if (@backingInt(level) > @backingInt(frontend.log_level)) return;
    var buffer: [1024:0]u8 = undefined;
    // one that doesn't fit is cut short
    const len = if (std.fmt.bufPrint(&buffer, "(" ++ @tagName(scope) ++ "): " ++ format, args)) |message| message.len else |_| buffer.len;
    buffer[len] = 0;
    const priority: ndk.LogPriority = switch (level) {
        .err => .err,
        .warn => .warn,
        .info => .info,
        .debug => .debug,
    };
    _ = ndk.__android_log_write(priority, "gez", &buffer);
}

var threaded: std.Io.Threaded = undefined;
var thread: ?std.Thread = null;
var activities: u32 = 0;

export fn Java_cc_hosaka_gez_Native_start(env: *ndk.JNIEnv, _: ndk.jobject, files: ndk.jstring, density: f32) void {
    activities += 1;
    if (activities > 1) return platform.setDensity(density);
    const gpa = std.heap.c_allocator;
    threaded = .init(gpa, .{});
    platform.start(threaded.io(), density);

    const chars = env.getStringUTFChars(files) orelse return;
    defer env.releaseStringUTFChars(files, chars);
    const files_dir = gpa.dupe(u8, std.mem.span(chars)) catch {
        log.err("gez can't start: out of memory", .{});
        return;
    };
    thread = std.Thread.spawn(.{}, run, .{files_dir}) catch |err| {
        log.err("gez can't start: {t}", .{err});
        gpa.free(files_dir);
        return;
    };
}

export fn Java_cc_hosaka_gez_Native_stop(_: *ndk.JNIEnv, _: ndk.jobject) void {
    activities -= 1;
    if (activities > 0) return;
    platform.quit();
    if (thread) |running| running.join();
    thread = null;
    platform.stop();
    threaded.deinit();
}

export fn Java_cc_hosaka_gez_Native_surfaceChanged(env: *ndk.JNIEnv, _: ndk.jobject, surface: ndk.jobject, width: ndk.jint, height: ndk.jint) void {
    const window = ndk.ANativeWindow_fromSurface(env, surface) orelse return;
    platform.setWindow(window, width, height);
}

export fn Java_cc_hosaka_gez_Native_surfaceDestroyed(env: *ndk.JNIEnv, _: ndk.jobject, surface: ndk.jobject) void {
    const window = ndk.ANativeWindow_fromSurface(env, surface) orelse return;
    defer ndk.ANativeWindow_release(window);
    platform.loseWindow(window);
}

export fn Java_cc_hosaka_gez_Native_density(_: *ndk.JNIEnv, _: ndk.jobject, density: f32) void {
    platform.setDensity(density);
}

export fn Java_cc_hosaka_gez_Native_touch(_: *ndk.JNIEnv, _: ndk.jobject, pointer: ndk.jint, x: f32, y: f32, down: ndk.jboolean) void {
    platform.touch(pointer, x, y, down != 0);
}

export fn Java_cc_hosaka_gez_Native_key(_: *ndk.JNIEnv, _: ndk.jobject, keycode: ndk.jint, down: ndk.jboolean, repeat: ndk.jboolean) ndk.jboolean {
    return @intFromBool(platform.key(keycode, down != 0, repeat != 0));
}

export fn Java_cc_hosaka_gez_Native_padConnected(env: *ndk.JNIEnv, _: ndk.jobject, device: ndk.jint, name: ndk.jstring) void {
    const chars = env.getStringUTFChars(name) orelse return;
    defer env.releaseStringUTFChars(name, chars);
    platform.padConnected(device, std.mem.span(chars));
}

export fn Java_cc_hosaka_gez_Native_padDisconnected(_: *ndk.JNIEnv, _: ndk.jobject, device: ndk.jint) void {
    platform.padDisconnected(device);
}

export fn Java_cc_hosaka_gez_Native_padButton(_: *ndk.JNIEnv, _: ndk.jobject, device: ndk.jint, keycode: ndk.jint, down: ndk.jboolean) ndk.jboolean {
    return @intFromBool(platform.padButton(device, keycode, down != 0));
}

export fn Java_cc_hosaka_gez_Native_padAxes(_: *ndk.JNIEnv, _: ndk.jobject, device: ndk.jint, x: f32, y: f32, z: f32, rz: f32, left_trigger: f32, right_trigger: f32, hat_x: f32, hat_y: f32) ndk.jboolean {
    return @intFromBool(platform.padAxes(device, .{ x, y, z, rz, left_trigger, right_trigger, hat_x, hat_y }));
}

fn run(files: []const u8) void {
    const gpa = std.heap.c_allocator;
    defer gpa.free(files);
    runApp(gpa, files) catch |err| switch (err) {
        error.StartFailed => {},
        else => log.err("gez can't start: {t}", .{err}),
    };
}

fn runApp(gpa: std.mem.Allocator, files: []const u8) !void {
    const io = threaded.io();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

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
        .joypad = true,
    });
    defer app.deinit();

    while (app.frame(.{})) {}
}
