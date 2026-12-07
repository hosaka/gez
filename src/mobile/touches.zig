//! The fingers on the screen, handed to raylib once a frame. The first finger down is the mouse.

const std = @import("std");

/// raylib's MAX_TOUCH_POINTS
pub const max_fingers = 8;

pub const Touch = struct { id: i32, x: f32, y: f32, down: bool };

pub const Finger = extern struct { id: i32, x: f32, y: f32 };

pub const Pointer = struct { x: f32, y: f32, down: bool };

/// off the screen, a lifted finger isn't over anything
const away: Pointer = .{ .x = -1, .y = -1, .down = false };

pub const Touches = @This();

queue: [64]Touch = undefined,
queued: usize = 0,
on_screen: [max_fingers]Finger = undefined,
count: usize = 0,
/// the mouse's finger, the first one down when none were
primary: ?i32 = null,
pointer: Pointer = away,

pub fn add(self: *Touches, touch: Touch) void {
    // a finger that moves only matters where it went last
    if (touch.down) {
        var i = self.queued;
        while (i > 0) {
            i -= 1;
            const queued = &self.queue[i];
            if (queued.id != touch.id) continue;
            if (!queued.down) break;
            queued.x = touch.x;
            queued.y = touch.y;
            return;
        }
    }
    if (self.queued == self.queue.len) return;
    self.queue[self.queued] = touch;
    self.queued += 1;
}

/// What's happened since the last frame. What would cut a tap shorter than a frame, or move a
/// click off where it came up, waits for the next one.
pub fn take(self: *Touches) void {
    var went_down: [max_fingers]i32 = undefined;
    var downs: usize = 0;
    var lifted = false;
    var taken: usize = 0;
    while (taken < self.queued) : (taken += 1) {
        const touch = self.queue[taken];
        const finger: Finger = .{ .id = touch.id, .x = touch.x, .y = touch.y };
        if (self.find(touch.id)) |i| {
            if (!touch.down) {
                if (std.mem.findScalar(i32, went_down[0..downs], touch.id) != null) break;
                self.count -= 1;
                self.on_screen[i] = self.on_screen[self.count];
                if (self.primary == touch.id) {
                    self.primary = null;
                    self.pointer.down = false;
                    lifted = true;
                }
                continue;
            }
            self.on_screen[i] = finger;
        } else {
            if (!touch.down) continue;
            if (self.count == 0 and lifted) break;
            if (self.count == max_fingers) continue;
            if (self.count == 0) self.primary = touch.id;
            self.on_screen[self.count] = finger;
            self.count += 1;
            went_down[downs] = touch.id;
            downs += 1;
        }
        if (self.primary == touch.id) self.pointer = .{ .x = touch.x, .y = touch.y, .down = true };
    }
    std.mem.copyForwards(Touch, self.queue[0 .. self.queued - taken], self.queue[taken..self.queued]);
    self.queued -= taken;
    if (self.primary == null and !lifted) self.pointer = away;
}

pub fn fingers(self: *const Touches) []const Finger {
    return self.on_screen[0..self.count];
}

fn find(self: *const Touches, id: i32) ?usize {
    for (self.fingers(), 0..) |finger, i| if (finger.id == id) return i;
    return null;
}

test "a tap quicker than a frame is down for one, then the pointer's lifted off the screen" {
    var touches: Touches = .{};
    touches.add(.{ .id = 0, .x = 10, .y = 20, .down = true });
    touches.add(.{ .id = 0, .x = 10, .y = 20, .down = false });
    touches.take();
    try std.testing.expectEqual(Pointer{ .x = 10, .y = 20, .down = true }, touches.pointer);
    try std.testing.expectEqual(1, touches.fingers().len);
    touches.take();
    try std.testing.expectEqual(Pointer{ .x = 10, .y = 20, .down = false }, touches.pointer);
    try std.testing.expectEqual(0, touches.fingers().len);
    touches.take();
    try std.testing.expectEqual(away, touches.pointer);
}

test "a finger's moves in a frame come to where it went last" {
    var touches: Touches = .{};
    touches.add(.{ .id = 0, .x = 0, .y = 0, .down = true });
    touches.add(.{ .id = 0, .x = 5, .y = 5, .down = true });
    touches.add(.{ .id = 0, .x = 9, .y = 9, .down = true });
    try std.testing.expectEqual(1, touches.queued);
    touches.take();
    try std.testing.expectEqual(Pointer{ .x = 9, .y = 9, .down = true }, touches.pointer);
}

test "only the first finger down is the mouse" {
    var touches: Touches = .{};
    touches.add(.{ .id = 0, .x = 1, .y = 1, .down = true });
    touches.add(.{ .id = 1, .x = 50, .y = 50, .down = true });
    touches.take();
    touches.add(.{ .id = 1, .x = 60, .y = 60, .down = true });
    touches.take();
    try std.testing.expectEqual(Pointer{ .x = 1, .y = 1, .down = true }, touches.pointer);
    try std.testing.expectEqual(2, touches.fingers().len);

    // nor does the second take its place when the first comes up
    touches.add(.{ .id = 0, .x = 1, .y = 1, .down = false });
    touches.take();
    touches.take();
    try std.testing.expectEqual(away, touches.pointer);
    try std.testing.expectEqual(Finger{ .id = 1, .x = 60, .y = 60 }, touches.fingers()[0]);

    // the next first finger is once they're all lifted
    touches.add(.{ .id = 1, .x = 60, .y = 60, .down = false });
    touches.add(.{ .id = 2, .x = 7, .y = 7, .down = true });
    touches.take();
    try std.testing.expectEqual(Pointer{ .x = 7, .y = 7, .down = true }, touches.pointer);
}

test "a finger going down as the mouse's comes up waits for the click to land" {
    var touches: Touches = .{};
    touches.add(.{ .id = 0, .x = 1, .y = 1, .down = true });
    touches.take();
    touches.add(.{ .id = 0, .x = 1, .y = 1, .down = false });
    touches.add(.{ .id = 1, .x = 30, .y = 30, .down = true });
    touches.take();
    try std.testing.expectEqual(Pointer{ .x = 1, .y = 1, .down = false }, touches.pointer);
    touches.take();
    try std.testing.expectEqual(Pointer{ .x = 30, .y = 30, .down = true }, touches.pointer);
}
