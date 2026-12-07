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

/// Kotlin's Native, which gez's thread asks for what only Android's UI thread can do
const Kotlin = struct {
    vm: *ndk.JavaVM,
    native: ndk.jobject,
    pick_rom: ndk.jmethodID,
    set_closable: ndk.jmethodID,
    haptic: ndk.jmethodID,
    /// gez's thread's, once it's started
    env: *ndk.JNIEnv = undefined,

    fn find(env: *ndk.JNIEnv, native: ndk.jobject) ?Kotlin {
        const class = env.getObjectClass(native);
        defer env.deleteLocalRef(class);
        const pick_rom = env.getMethodID(class, "pickRom", "()V");
        const set_closable = env.getMethodID(class, "setClosable", "(Z)V");
        const haptic = env.getMethodID(class, "haptic", "()V");
        if (env.exceptionCheck()) {
            env.exceptionDescribe();
            env.exceptionClear();
            return null;
        }
        return .{ .vm = env.getJavaVM() orelse return null, .native = env.newGlobalRef(native), .pick_rom = pick_rom, .set_closable = set_closable, .haptic = haptic };
    }

    fn call(self: Kotlin, method: ndk.jmethodID, args: []const ndk.jvalue) void {
        self.env.callVoidMethod(self.native, method, args);
        if (self.env.exceptionCheck()) {
            self.env.exceptionDescribe();
            self.env.exceptionClear();
        }
    }
};
var kotlin: Kotlin = undefined;

export fn Java_cc_hosaka_gez_Native_start(env: *ndk.JNIEnv, native: ndk.jobject, files: ndk.jstring, roms: ndk.jstring) void {
    activities += 1;
    if (activities > 1) return;
    const gpa = std.heap.c_allocator;
    kotlin = Kotlin.find(env, native) orelse {
        log.err("gez can't start: Kotlin's Native isn't as it expects", .{});
        return;
    };
    threaded = .init(gpa, .{});
    platform.start(threaded.io());

    const dirs = Dirs.dupe(gpa, env, files, roms) catch {
        log.err("gez can't start: out of memory", .{});
        return;
    };
    thread = std.Thread.spawn(.{}, run, .{dirs}) catch |err| {
        log.err("gez can't start: {t}", .{err});
        dirs.free(gpa);
        return;
    };
}

export fn Java_cc_hosaka_gez_Native_stop(env: *ndk.JNIEnv, _: ndk.jobject) void {
    activities -= 1;
    if (activities > 0) return;
    platform.quit();
    if (thread) |running| running.join();
    thread = null;
    platform.stop();
    threaded.deinit();
    env.deleteGlobalRef(kotlin.native);
}

/// Where gez keeps its files, and the ROMs among them
const Dirs = struct {
    files: []const u8,
    roms: []const u8,

    fn dupe(gpa: std.mem.Allocator, env: *ndk.JNIEnv, files: ndk.jstring, roms: ndk.jstring) !Dirs {
        const files_dir = try dupeString(gpa, env, files);
        errdefer gpa.free(files_dir);
        return .{ .files = files_dir, .roms = try dupeString(gpa, env, roms) };
    }

    fn free(self: Dirs, gpa: std.mem.Allocator) void {
        gpa.free(self.files);
        gpa.free(self.roms);
    }
};

fn dupeString(gpa: std.mem.Allocator, env: *ndk.JNIEnv, string: ndk.jstring) ![]const u8 {
    const chars = env.getStringUTFChars(string) orelse return error.OutOfMemory;
    defer env.releaseStringUTFChars(string, chars);
    return gpa.dupe(u8, std.mem.span(chars));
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

export fn Java_cc_hosaka_gez_Native_configure(_: *ndk.JNIEnv, _: ndk.jobject, density: f32, dark: ndk.jboolean) void {
    platform.configure(density, dark != 0);
}

export fn Java_cc_hosaka_gez_Native_insets(_: *ndk.JNIEnv, _: ndk.jobject, top: ndk.jint, right: ndk.jint, bottom: ndk.jint, left: ndk.jint) void {
    platform.setInsets(top, right, bottom, left);
}

export fn Java_cc_hosaka_gez_Native_picked(env: *ndk.JNIEnv, _: ndk.jobject, path: ndk.jstring) void {
    const chars = env.getStringUTFChars(path) orelse return;
    defer env.releaseStringUTFChars(path, chars);
    platform.pick(std.mem.span(chars));
}

export fn Java_cc_hosaka_gez_Native_back(_: *ndk.JNIEnv, _: ndk.jobject) void {
    platform.back();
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

fn run(dirs: Dirs) void {
    const gpa = std.heap.c_allocator;
    defer dirs.free(gpa);
    kotlin.env = kotlin.vm.attachCurrentThread() orelse return log.err("gez can't start: its thread can't call Kotlin", .{});
    defer kotlin.vm.detachCurrentThread();
    runApp(gpa, dirs) catch |err| switch (err) {
        error.StartFailed => {},
        else => log.err("gez can't start: {t}", .{err}),
    };
}

fn runApp(gpa: std.mem.Allocator, dirs: Dirs) !void {
    const io = threaded.io();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const files = dirs.files;
    const roms = dirs.roms;

    try frontend.makeRoms(io, roms);

    const app = try gpa.create(frontend.App);
    defer gpa.destroy(app);
    try app.init(gpa, io, .{
        .config_path = try std.fs.path.join(arena, &.{ files, "config.zon" }),
        .state_path = try std.fs.path.join(arena, &.{ files, "state.zon" }),
        .start_directory = roms,
        .resources_dir = try std.fs.path.join(arena, &.{ files, "resources" }),
        .file_dialog = pickRom,
        .haptic = vibrate,
        .picker_top = roms,
        .can_quit = false,
        .joypad = true,
    });
    defer app.deinit();

    var picked: [std.fs.max_path_bytes]u8 = undefined;
    var closable = false;
    while (true) {
        if (!platform.drawing()) {
            app.toBackground();
            if (!platform.waitForWindow()) break;
            app.toForeground();
        }
        if (!app.frame(platform.host(&picked))) break;
        if (app.closable() != closable) {
            closable = !closable;
            kotlin.call(kotlin.set_closable, &.{.{ .z = @intFromBool(closable) }});
        }
    }
}

fn pickRom() void {
    kotlin.call(kotlin.pick_rom, &.{});
}

fn vibrate() void {
    kotlin.call(kotlin.haptic, &.{});
}
