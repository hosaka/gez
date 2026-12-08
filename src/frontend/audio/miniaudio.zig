//! Plays the APU's sound on the default playback device with miniaudio.
//! https://miniaud.io/docs/manual/index.html

const std = @import("std");
const builtin = @import("builtin");
const zaudio = @import("zaudio");

const Frame = @import("gez").AudioFrame;

/// Frames on their way to the device, a third of a second's worth at 48 kHz. The emulator adds to
/// it after each frame it runs, and miniaudio takes from it on its own thread.
const RingSize = 1 << 14;
var ring: [RingSize]Frame = undefined;
var queued = std.atomic.Value(usize).init(0); // ever added, only the emulator moves it on
var played = std.atomic.Value(usize).init(0); // ever played, only the device moves it on

var context: ?*zaudio.Context = null;
var device: *zaudio.Device = undefined;
var device_rate: u32 = 0;
/// How many frames it tries to keep queued: 50 ms, enough to cover a late frame without lagging
var target: usize = 0;

// only the device's thread uses these
var playing = false;
var last: Frame = .{};

pub fn init(allocator: std.mem.Allocator) !void {
    zaudio.init(allocator);
    errdefer zaudio.deinit();

    var config = zaudio.Device.Config.init(.playback);
    config.playback.format = .float32;
    config.playback.channels = 2;
    config.sample_rate = 0; // the device's own, so miniaudio doesn't resample
    config.data_callback = play;
    if (builtin.os.tag == .ios) context = try gameContext();
    errdefer if (context) |made| made.destroy();
    device = try zaudio.Device.create(context, config);
    errdefer device.destroy();
    device_rate = device.getSampleRate();
    target = device_rate / 20;
    try device.start();
}

/// Until `unpause`, it doesn't play
pub fn pause() void {
    device.stop() catch |err| std.log.warn("can't stop the sound: {t}", .{err});
}

pub fn unpause() void {
    device.start() catch |err| std.log.warn("can't start the sound: {t}", .{err});
}

pub fn deinit() void {
    device.destroy();
    if (context) |made| made.destroy();
    zaudio.deinit();
}

/// iOS plays music's sound through the silent switch and over what else is playing, and a game's
/// with them
fn gameContext() !*zaudio.Context {
    var config = zaudio.Context.Config.init();
    config.coreaudio.session_category = .ambient;
    return zaudio.Context.create(&.{}, config);
}

/// The sample rate to make sound at. It's the device's, nudged by up to half a percent to keep the
/// queue near its target as the emulator's clock and the device's drift apart.
pub fn sampleRate() u32 {
    const waiting: f32 = @floatFromInt(queued.load(.monotonic) - played.load(.monotonic));
    const goal: f32 = @floatFromInt(target);
    const nudge = 1 + 0.005 * std.math.clamp((goal - waiting) / goal, -1, 1);
    return @intFromFloat(@as(f32, @floatFromInt(device_rate)) * nudge);
}

/// How loud it plays, from 0 for silent to 1 for the sound as the APU makes it. The device
/// scales what it plays, so it changes straight away, even for sound already queued.
pub fn setVolume(volume: f32) void {
    device.setMasterVolume(std.math.clamp(volume, 0, 1)) catch |err| std.log.warn("can't set the volume: {t}", .{err});
}

/// Adds frames for the device to play. What doesn't fit is dropped.
pub fn queue(frames: []const Frame) void {
    const start = queued.load(.monotonic);
    const room = RingSize - (start - played.load(.acquire));
    const count = @min(frames.len, room);
    for (frames[0..count], start..) |frame, i| ring[i % RingSize] = frame;
    queued.store(start + count, .release);
}

/// miniaudio calls this on its own thread whenever the device wants more
fn play(_: *zaudio.Device, output: ?*anyopaque, _: ?*const anyopaque, frame_count: u32) callconv(.c) void {
    const out: [*]Frame = @ptrCast(@alignCast(output orelse return));
    const end = queued.load(.acquire);
    var next = played.load(.monotonic);
    // it waits for the queue to fill up to the target before playing, at the start and whenever it
    // runs out, and meanwhile holds the last level so it doesn't click
    if (!playing and end - next >= target) playing = true;
    for (out[0..frame_count]) |*frame| {
        if (playing and next != end) {
            last = ring[next % RingSize];
            next += 1;
        } else {
            playing = false;
        }
        frame.* = last;
    }
    played.store(next, .release);
}
