//! gez on iOS, which the app in src/mobile/ios runs a frame of each time the display refreshes, on
//! the main thread that UIKit hands it everything on. Its files are kept in the app's Application
//! Support, and the ROMs in Documents, which the Files app shows.

const std = @import("std");
const frontend = @import("frontend");
const Touches = @import("touches.zig");

const log = std.log.scoped(.ios);

pub const std_options: std.Options = .{
    .log_level = .debug,
    .logFn = frontend.log,
};

extern fn GezResize(width: c_int, height: c_int, scale: f32) void;
extern fn GezSetPointer(x: f32, y: f32, down: bool) void;
extern fn GezSetTouches(count: c_int, fingers: [*]const Touches.Finger) void;
extern fn GezKey(key: c_int, down: bool, repeat: bool) void;
extern fn GezSetGamepad(gamepad: c_int, name: ?[*:0]const u8, buttons: u32, axes: *const [8]f32) void;
extern fn GezAway(away: bool) void;
extern fn GezKeyFromHid(usage: c_int) c_int;
extern fn SetTargetFPS(fps: c_int) void;

/// What only the app can do, on the main thread
const Callbacks = extern struct {
    pick_rom: *const fn () callconv(.c) void,
    haptic: *const fn () callconv(.c) void,
};

var threaded: std.Io.Threaded = undefined;
var app: frontend.App = undefined;
var callbacks: Callbacks = undefined;
var started = false;
var away = false;

/// What's come from UIKit since the last frame
var pending: struct {
    /// the drawable's, in pixels
    width: c_int = 0,
    height: c_int = 0,
    /// pixels to a point
    scale: f32 = 1,
    dark: bool = false,
    insets: frontend.App.Insets = .{},
    picked: [std.fs.max_path_bytes]u8 = undefined,
    picked_len: usize = 0,
    keys: [32]Key = undefined,
    key_count: usize = 0,
    pads: [max_pads]Pad = @splat(.{}),
    touches: Touches = .{},
} = .{};

/// raylib's
const Key = struct { key: c_int, down: bool };

/// raylib's MAX_GAMEPADS
const max_pads = 4;

const Pad = struct {
    /// the app's id for it, null for an empty slot
    device: ?c_int = null,
    name: [64:0]u8 = @splat(0),
    /// one bit for each of raylib's buttons
    buttons: u32 = 0,
    /// the left stick's, the right's, the triggers' and the hat's
    axes: [8]f32 = @splat(0),
};

/// Once the drawable's size is known, with the GL context gez draws with current. The app lives as
/// long as the process does, so nothing it's started with is let go of.
export fn gez_start(files: [*:0]const u8, roms: [*:0]const u8, given: Callbacks) bool {
    if (started) return true;
    callbacks = given;
    start(std.mem.span(files), std.mem.span(roms)) catch |err| switch (err) {
        error.StartFailed => return false,
        else => {
            log.err("gez can't start: {t}", .{err});
            return false;
        },
    };
    // the display link paces the frames, and raylib waiting for its own time as well would miss them
    SetTargetFPS(0);
    started = true;
    return true;
}

fn start(files: []const u8, roms_dir: []const u8) !void {
    const gpa = std.heap.c_allocator;
    threaded = .init(gpa, .{});
    const io = threaded.io();
    const roms = try gpa.dupe(u8, roms_dir);
    try frontend.makeRoms(io, roms);
    try app.init(gpa, io, .{
        .config_path = try std.fs.path.join(gpa, &.{ files, "config.zon" }),
        .state_path = try std.fs.path.join(gpa, &.{ files, "state.zon" }),
        .start_directory = roms,
        .resources_dir = try std.fs.path.join(gpa, &.{ files, "resources" }),
        .file_dialog = pickRom,
        .haptic = haptic,
        .picker_top = roms,
        .can_quit = false,
        .joypad = true,
    });
}

fn pickRom() void {
    callbacks.pick_rom();
}

fn haptic() void {
    callbacks.haptic();
}

export fn gez_frame() void {
    if (!started) return;
    const picked = pending.picked[0..pending.picked_len];
    defer pending.picked_len = 0;
    _ = app.frame(.{
        .prefers_dark = pending.dark,
        .picked = if (picked.len > 0) picked else null,
        .insets = pending.insets,
    });
}

/// Before the app's in the background, where it mustn't draw
export fn gez_background() void {
    if (!started or away) return;
    away = true;
    GezAway(true);
    app.toBackground();
}

export fn gez_foreground() void {
    if (!started or !away) return;
    away = false;
    app.toForeground();
    GezAway(false);
}

export fn gez_resize(width: c_int, height: c_int, scale: f32) void {
    pending.width = width;
    pending.height = height;
    pending.scale = scale;
    if (started) GezResize(width, height, scale);
}

/// The safe area, in points, which are the layout's units
export fn gez_insets(top: f32, right: f32, bottom: f32, left: f32) void {
    pending.insets = .{ .top = units(top), .right = units(right), .bottom = units(bottom), .left = units(left) };
}

/// Rounded up to stay clear of what's in them
fn units(points: f32) u16 {
    return @intFromFloat(@ceil(@max(0, points)));
}

export fn gez_dark(dark: bool) void {
    pending.dark = dark;
}

export fn gez_picked(path: [*:0]const u8) void {
    const span = std.mem.span(path);
    if (span.len > pending.picked.len) return log.err("can't open {s}, its path's too long", .{span});
    @memcpy(pending.picked[0..span.len], span);
    pending.picked_len = span.len;
}

/// In the drawable's pixels
export fn gez_touch(id: c_int, x: f32, y: f32, down: bool) void {
    pending.touches.add(.{ .id = id, .x = x, .y = y, .down = down });
}

/// A keyboard's key, by its USB HID usage. False for one that isn't gez's, for UIKit to have.
export fn gez_key(usage: c_int, down: bool) bool {
    const key = GezKeyFromHid(usage);
    if (key == 0) return false;
    if (pending.key_count == pending.keys.len) return true;
    pending.keys[pending.key_count] = .{ .key = key, .down = down };
    pending.key_count += 1;
    return true;
}

/// A gamepad as it is now, which takes the first empty slot when gez hasn't seen it before, if
/// there is one
export fn gez_pad(device: c_int, name: [*:0]const u8, buttons: u32, axes: *const [8]f32) void {
    const pad = findPad(device) orelse findPad(null) orelse return;
    if (pad.device == null) {
        pad.* = .{ .device = device };
        const span = std.mem.span(name);
        const len = @min(span.len, pad.name.len);
        @memcpy(pad.name[0..len], span[0..len]);
    }
    pad.buttons = buttons;
    pad.axes = axes.*;
}

export fn gez_pad_gone(device: c_int) void {
    if (findPad(device)) |pad| pad.* = .{};
}

fn findPad(device: ?c_int) ?*Pad {
    for (&pending.pads) |*pad| if (pad.device == device) return pad;
    return null;
}

/// The GL context is the app's, and it's current already
export fn gezInitGraphics(_: bool) bool {
    if (pending.width == 0 or pending.height == 0) {
        log.err("gez can't start before its drawable has a size", .{});
        return false;
    }
    GezResize(pending.width, pending.height, pending.scale);
    return true;
}

export fn gezCloseGraphics() void {}

/// The app presents what's drawn, once the frame's done
export fn gezSwapBuffers() void {}

export fn gezPollEvents() void {
    for (pending.keys[0..pending.key_count]) |next| GezKey(next.key, next.down, false);
    pending.key_count = 0;
    for (&pending.pads, 0..) |*pad, gamepad| {
        GezSetGamepad(@intCast(gamepad), if (pad.device != null) &pad.name else null, pad.buttons, &pad.axes);
    }
    pending.touches.take();
    const fingers = pending.touches.fingers();
    GezSetTouches(@intCast(fingers.len), fingers.ptr);
    const pointer = pending.touches.pointer;
    GezSetPointer(pointer.x, pointer.y, pointer.down);
}
