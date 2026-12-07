//! The window GezActivity's SurfaceView hands over from Android's UI thread, which gez draws into
//! with EGL from its own thread.

const std = @import("std");
const frontend = @import("frontend");
const ndk = @import("ndk.zig");
const Touches = @import("touches.zig");

const log = std.log.scoped(.android);

extern fn GezResize(width: c_int, height: c_int, scale: f32) void;
extern fn GezSetPointer(x: f32, y: f32, down: bool) void;
extern fn GezSetTouches(count: c_int, fingers: [*]const Touches.Finger) void;
extern fn GezKey(key: c_int, down: bool, repeat: bool) void;
extern fn GezSetGamepad(gamepad: c_int, name: ?[*:0]const u8, buttons: u32, axes: *const [8]f32) void;
extern fn GezClose() void;
extern fn GezAway(away: bool) void;
extern fn GezKeyFromAndroid(keycode: c_int) c_int;
extern fn GezGamepadButtonFromAndroid(keycode: c_int) c_int;

/// What the UI thread hands over to gez, under `mutex`
const Handover = struct {
    /// the UI thread's own reference
    window: ?*ndk.ANativeWindow = null,
    width: i32 = 0,
    height: i32 = 0,
    density: f32 = 1,
    dark: bool = false,
    /// in the window's pixels
    insets: struct { top: i32 = 0, right: i32 = 0, bottom: i32 = 0, left: i32 = 0 } = .{},
    picked: [std.fs.max_path_bytes]u8 = undefined,
    picked_len: usize = 0,
    back: bool = false,
    keys: [32]Key = undefined,
    key_count: usize = 0,
    pads: [max_pads]Pad = @splat(.{}),
    touches: Touches = .{},
    quit: bool = false,
    drawing: ?*ndk.ANativeWindow = null,
};

var io: std.Io = undefined;
var mutex: std.Io.Mutex = .init;
var changed: std.Io.Condition = .init;
var handover: Handover = .{};

/// For a new gez, before its thread starts
pub fn start(threads: std.Io) void {
    io = threads;
    handover = .{};
}

pub fn stop() void {
    if (handover.window) |window| ndk.ANativeWindow_release(window);
    handover.window = null;
}

pub fn setWindow(window: *ndk.ANativeWindow, width: i32, height: i32) void {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    if (handover.window) |old| ndk.ANativeWindow_release(old);
    handover.window = window;
    handover.width = width;
    handover.height = height;
    changed.broadcast(io);
}

/// Waits for gez to stop drawing into the window
pub fn loseWindow(window: *ndk.ANativeWindow) void {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    if (handover.window == window) {
        ndk.ANativeWindow_release(window);
        handover.window = null;
        changed.broadcast(io);
    }
    while (handover.drawing == window) changed.waitUncancelable(io, &mutex);
}

pub fn configure(density: f32, dark: bool) void {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    handover.density = density;
    handover.dark = dark;
}

pub fn setInsets(top: i32, right: i32, bottom: i32, left: i32) void {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    handover.insets = .{ .top = top, .right = right, .bottom = bottom, .left = left };
}

pub fn pick(path: []const u8) void {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    if (path.len > handover.picked.len) return log.err("can't open {s}, its path's too long", .{path});
    @memcpy(handover.picked[0..path.len], path);
    handover.picked_len = path.len;
}

pub fn back() void {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    handover.back = true;
}

/// What's come from Android since the last frame, a picked ROM's path in `buffer`
pub fn host(buffer: *[std.fs.max_path_bytes]u8) frontend.App.Host {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    defer {
        handover.picked_len = 0;
        handover.back = false;
    }
    const picked = buffer[0..handover.picked_len];
    @memcpy(picked, handover.picked[0..handover.picked_len]);
    return .{
        .prefers_dark = handover.dark,
        .picked = if (picked.len > 0) picked else null,
        .insets = .{
            .top = units(handover.insets.top),
            .right = units(handover.insets.right),
            .bottom = units(handover.insets.bottom),
            .left = units(handover.insets.left),
        },
        .back = handover.back,
    };
}

/// The layout's, rounded up to stay clear of what's in the pixels
fn units(pixels: i32) u16 {
    return @intFromFloat(@ceil(@as(f32, @floatFromInt(pixels)) / handover.density));
}

/// Whether gez has a window to draw into
pub fn drawing() bool {
    return egl.window != null;
}

/// Waits for a window to draw into, while gez can't be seen. False once it's time to quit.
pub fn waitForWindow() bool {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    GezAway(true);
    defer GezAway(false);
    while (!handover.quit) {
        const window = handover.window orelse {
            changed.waitUncancelable(io, &mutex);
            continue;
        };
        if (attach(window)) break;
        log.err("can't draw into the new window: 0x{x}", .{ndk.eglGetError()});
        ndk.ANativeWindow_release(window);
        handover.window = null;
    } else return false;
    if (handover.width != egl.width or handover.height != egl.height or handover.density != egl.density) resize();
    return true;
}

pub fn touch(id: i32, x: f32, y: f32, down: bool) void {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    handover.touches.add(.{ .id = id, .x = x, .y = y, .down = down });
}

/// False for a key that isn't gez's, for Android to have
pub fn key(keycode: i32, down: bool, repeat: bool) bool {
    const raylib_key = GezKeyFromAndroid(keycode);
    if (raylib_key == 0) return false;
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    if (handover.key_count == handover.keys.len) return true;
    handover.keys[handover.key_count] = .{ .key = raylib_key, .down = down, .repeat = repeat };
    handover.key_count += 1;
    return true;
}

/// In the first empty slot, if there is one
pub fn padConnected(device: i32, name: []const u8) void {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    if (findPad(device) != null) return;
    const pad = findPad(null) orelse return;
    pad.* = .{ .device = device };
    const len = @min(name.len, pad.name.len);
    @memcpy(pad.name[0..len], name[0..len]);
}

pub fn padDisconnected(device: i32) void {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    if (findPad(device)) |pad| pad.* = .{};
}

/// False for a button that isn't a gamepad's, or a gamepad gez hasn't got a slot for
pub fn padButton(device: i32, keycode: i32, down: bool) bool {
    const button = GezGamepadButtonFromAndroid(keycode);
    if (button == 0) return false;
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    const pad = findPad(device) orelse return false;
    const bit = @as(u32, 1) << @intCast(button);
    if (down) pad.buttons |= bit else pad.buttons &= ~bit;
    return true;
}

pub fn padAxes(device: i32, axes: [8]f32) bool {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    const pad = findPad(device) orelse return false;
    pad.axes = axes;
    return true;
}

fn findPad(device: ?i32) ?*Pad {
    for (&handover.pads) |*pad| if (pad.device == device) return pad;
    return null;
}

/// raylib's
const Key = struct { key: c_int, down: bool, repeat: bool };

/// raylib's MAX_GAMEPADS
const max_pads = 4;

const Pad = struct {
    /// Android's id for it, null for an empty slot
    device: ?i32 = null,
    name: [64:0]u8 = @splat(0),
    /// one bit for each of raylib's buttons
    buttons: u32 = 0,
    /// the left stick's, the right's, the triggers' and the hat's
    axes: [8]f32 = @splat(0),
};

pub fn quit() void {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    handover.quit = true;
    changed.broadcast(io);
}

var egl: struct {
    display: ndk.EGLDisplay = ndk.EGL_NO_DISPLAY,
    config: ndk.EGLConfig = null,
    context: ndk.EGLContext = ndk.EGL_NO_CONTEXT,
    surface: ndk.EGLSurface = ndk.EGL_NO_SURFACE,
    window: ?*ndk.ANativeWindow = null,
    /// what raylib was told last
    width: i32 = 0,
    height: i32 = 0,
    density: f32 = 0,
} = .{};

/// Waits for a window to draw into
export fn gezInitGraphics(multisampled: bool) bool {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    while (handover.window == null and !handover.quit) changed.waitUncancelable(io, &mutex);
    if (handover.quit) return false;

    egl.display = ndk.eglGetDisplay(ndk.EGL_DEFAULT_DISPLAY);
    if (ndk.eglInitialize(egl.display, null, null) == ndk.EGL_FALSE) {
        log.err("can't initialize EGL: 0x{x}", .{ndk.eglGetError()});
        return false;
    }
    egl.config = chooseConfig(multisampled) orelse {
        closeGraphics();
        return false;
    };
    egl.context = ndk.eglCreateContext(egl.display, egl.config, ndk.EGL_NO_CONTEXT, &[_]ndk.EGLint{ ndk.EGL_CONTEXT_CLIENT_VERSION, 2, ndk.EGL_NONE });
    if (egl.context == ndk.EGL_NO_CONTEXT or !attach(handover.window.?)) {
        log.err("can't draw into the window: 0x{x}", .{ndk.eglGetError()});
        closeGraphics();
        return false;
    }
    resize();
    return true;
}

export fn gezCloseGraphics() void {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    closeGraphics();
}

export fn gezSwapBuffers() void {
    _ = ndk.eglSwapBuffers(egl.display, egl.surface);
}

/// A window that's gone is let go of, and gez draws into the one that's taken its place
export fn gezPollEvents() void {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    if (handover.quit) return GezClose();
    if (handover.window != egl.window) {
        detach();
        if (handover.window) |window| if (!attach(window)) log.err("can't draw into the new window: 0x{x}", .{ndk.eglGetError()});
    }
    if (egl.window == null) return;

    if (handover.width != egl.width or handover.height != egl.height or handover.density != egl.density) resize();

    for (handover.keys[0..handover.key_count]) |next| GezKey(next.key, next.down, next.repeat);
    handover.key_count = 0;
    for (&handover.pads, 0..) |*pad, gamepad| {
        GezSetGamepad(@intCast(gamepad), if (pad.device != null) &pad.name else null, pad.buttons, &pad.axes);
    }
    handover.touches.take();
    const fingers = handover.touches.fingers();
    GezSetTouches(@intCast(fingers.len), fingers.ptr);
    const pointer = handover.touches.pointer;
    GezSetPointer(pointer.x, pointer.y, pointer.down);
}

fn chooseConfig(multisampled: bool) ?ndk.EGLConfig {
    const samples: []const ndk.EGLint = if (multisampled) &.{ 4, 0 } else &.{0};
    for (samples) |count| {
        const attributes = [_]ndk.EGLint{
            ndk.EGL_RENDERABLE_TYPE, ndk.EGL_OPENGL_ES2_BIT,
            ndk.EGL_SURFACE_TYPE,    ndk.EGL_WINDOW_BIT,
            ndk.EGL_RED_SIZE,        8,
            ndk.EGL_GREEN_SIZE,      8,
            ndk.EGL_BLUE_SIZE,       8,
            ndk.EGL_SAMPLE_BUFFERS,  @intFromBool(count > 0),
            ndk.EGL_SAMPLES,         count,
            ndk.EGL_NONE,
        };
        var config: ndk.EGLConfig = null;
        var found: ndk.EGLint = 0;
        if (ndk.eglChooseConfig(egl.display, &attributes, &config, 1, &found) == ndk.EGL_TRUE and found > 0) return config;
    }
    log.err("there's no EGL config to draw with: 0x{x}", .{ndk.eglGetError()});
    return null;
}

fn attach(window: *ndk.ANativeWindow) bool {
    var format: ndk.EGLint = 0;
    _ = ndk.eglGetConfigAttrib(egl.display, egl.config, ndk.EGL_NATIVE_VISUAL_ID, &format);
    _ = ndk.ANativeWindow_setBuffersGeometry(window, 0, 0, format);
    egl.surface = ndk.eglCreateWindowSurface(egl.display, egl.config, window, null);
    if (egl.surface == ndk.EGL_NO_SURFACE) return false;
    if (ndk.eglMakeCurrent(egl.display, egl.surface, egl.surface, egl.context) == ndk.EGL_FALSE) {
        _ = ndk.eglDestroySurface(egl.display, egl.surface);
        egl.surface = ndk.EGL_NO_SURFACE;
        return false;
    }
    ndk.ANativeWindow_acquire(window);
    egl.window = window;
    handover.drawing = window;
    return true;
}

/// The context stays, with the textures in it, for the next window
fn detach() void {
    const window = egl.window orelse return;
    _ = ndk.eglMakeCurrent(egl.display, ndk.EGL_NO_SURFACE, ndk.EGL_NO_SURFACE, egl.context);
    _ = ndk.eglDestroySurface(egl.display, egl.surface);
    egl.surface = ndk.EGL_NO_SURFACE;
    ndk.ANativeWindow_release(window);
    egl.window = null;
    handover.drawing = null;
    changed.broadcast(io);
}

fn closeGraphics() void {
    detach();
    if (egl.display == ndk.EGL_NO_DISPLAY) return;
    _ = ndk.eglMakeCurrent(egl.display, ndk.EGL_NO_SURFACE, ndk.EGL_NO_SURFACE, ndk.EGL_NO_CONTEXT);
    if (egl.context != ndk.EGL_NO_CONTEXT) _ = ndk.eglDestroyContext(egl.display, egl.context);
    _ = ndk.eglTerminate(egl.display);
    egl = .{};
}

fn resize() void {
    egl.width = handover.width;
    egl.height = handover.height;
    egl.density = handover.density;
    GezResize(egl.width, egl.height, egl.density);
}
