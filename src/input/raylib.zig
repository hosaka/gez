//! The buttons held down, from the keyboard and the first gamepad. It goes with the raylib
//! renderer, raylib only sees input for its own window.

const std = @import("std");
const rl = @import("raylib");

const Button = @import("../joypad.zig").Button;

/// mGBA's keys
const keys = [_]struct { rl.KeyboardKey, Button }{
    .{ .right, .right },
    .{ .left, .left },
    .{ .up, .up },
    .{ .down, .down },
    .{ .x, .a },
    .{ .z, .b },
    .{ .backspace, .select },
    .{ .enter, .start },
};

/// The face buttons where they are on the console, A on the right and B below it to the left
const gamepad_buttons = [_]struct { rl.GamepadButton, Button }{
    .{ .left_face_right, .right },
    .{ .left_face_left, .left },
    .{ .left_face_up, .up },
    .{ .left_face_down, .down },
    .{ .right_face_right, .a },
    .{ .right_face_down, .b },
    .{ .middle_left, .select },
    .{ .middle_right, .start },
};

/// How far the left stick goes before it counts as the d-pad
const stick_dead_zone = 0.5;

/// The keys that went down since the last frame.
pub const Presses = struct {
    keys: std.StaticBitSet(max_keys) = .empty,

    /// raylib's MAX_KEYBOARD_KEYS, its key codes are below it
    const max_keys = 512;

    /// Empties raylib's queue of presses, so only once a frame
    pub fn take() Presses {
        var presses: Presses = .{};
        while (true) {
            const key = rl.getKeyPressed();
            if (key == .null) break;
            const code: usize = @intCast(@backingInt(key));
            if (code < max_keys) presses.keys.set(code);
        }
        return presses;
    }

    pub fn has(self: Presses, key: rl.KeyboardKey) bool {
        const code: usize = @intCast(@backingInt(key));
        return code < max_keys and self.keys.isSet(code);
    }
};

/// A key that went down since the last frame counts as held for this one, even if it's already
/// back up, so the shortest tap still lasts a frame
pub fn held(presses: Presses) std.EnumSet(Button) {
    var buttons: std.EnumSet(Button) = .empty;
    for (keys) |key| {
        if (rl.isKeyDown(key[0]) or presses.has(key[0])) buttons.insert(key[1]);
    }

    const gamepad = 0;
    if (!rl.isGamepadAvailable(gamepad)) return buttons;
    for (gamepad_buttons) |button| {
        if (rl.isGamepadButtonDown(gamepad, button[0])) buttons.insert(button[1]);
    }
    const x = rl.getGamepadAxisMovement(gamepad, .left_x);
    const y = rl.getGamepadAxisMovement(gamepad, .left_y);
    if (x > stick_dead_zone) buttons.insert(.right);
    if (x < -stick_dead_zone) buttons.insert(.left);
    if (y > stick_dead_zone) buttons.insert(.down);
    if (y < -stick_dead_zone) buttons.insert(.up);
    return buttons;
}
