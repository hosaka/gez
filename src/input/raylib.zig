//! The buttons held down, from the keyboard and the first gamepad. It goes with the raylib
//! renderer, raylib only sees input for its own window.

const std = @import("std");
const rl = @import("raylib");

const Button = @import("../joypad.zig").Button;
const Bindings = @import("bindings.zig").Bindings;
const Command = @import("bindings.zig").Command;
const Key = @import("bindings.zig").Key;
const Shortcuts = @import("bindings.zig").Shortcuts;

/// mGBA's keys
pub const default_bindings: Bindings = .init(.{
    .right = code(.right),
    .left = code(.left),
    .up = code(.up),
    .down = code(.down),
    .a = code(.x),
    .b = code(.z),
    .select = code(.backspace),
    .start = code(.enter),
});

/// With Ctrl
pub const default_shortcuts: Shortcuts = .init(.{
    .open_rom = code(.o),
    .pause = code(.p),
    .fast_forward = code(.f),
    .mute = code(.m),
    .reset = code(.r),
    .save_state = code(.s),
    .load_state = code(.l),
    .quit = code(.q),
    .scale_up = wheel_up,
    .scale_down = wheel_down,
    .debug = code(.d),
});

fn code(key: rl.KeyboardKey) Key {
    return @intCast(@backingInt(key));
}

/// The mouse wheel turning a notch counts as a key, with a code past raylib's MAX_KEYBOARD_KEYS
const wheel_up: Key = 512;
const wheel_down: Key = 513;

/// How far the wheel's turned towards the next notch. A touchpad turns it a little at a time.
var wheel_turned: f32 = 0;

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

    /// the keys' codes, and the wheel's after them
    const max_keys = wheel_down + 1;

    /// Empties raylib's queue of presses, so only once a frame. A notch of the wheel is a press.
    pub fn take() Presses {
        var presses: Presses = .{};
        while (true) {
            const key = rl.getKeyPressed();
            if (key == .null) break;
            if (code(key) < max_keys) presses.keys.set(code(key));
        }

        const turn = rl.getMouseWheelMove();
        // the other way starts over
        if (turn * wheel_turned < 0) wheel_turned = 0;
        wheel_turned += turn;
        if (wheel_turned >= 1) {
            presses.keys.set(wheel_up);
            wheel_turned -= 1;
        } else if (wheel_turned <= -1) {
            presses.keys.set(wheel_down);
            wheel_turned += 1;
        }
        return presses;
    }

    pub fn has(self: Presses, key: rl.KeyboardKey) bool {
        return self.hasCode(code(key));
    }

    fn hasCode(self: Presses, key: Key) bool {
        return key < max_keys and self.keys.isSet(key);
    }

    /// One of the keys, for a binding to take
    pub fn first(self: Presses) ?Key {
        return @intCast(self.keys.findFirstSet() orelse return null);
    }

    /// One of the keys that isn't Ctrl, for a shortcut to take. It's pressed with Ctrl, which
    /// usually goes down first.
    pub fn firstExceptCtrl(self: Presses) ?Key {
        var keys = self.keys.iterator(.{});
        while (keys.next()) |key| {
            if (key != code(.left_control) and key != code(.right_control)) return @intCast(key);
        }
        return null;
    }
};

/// The command whose key went down with Ctrl since the last frame, if one did. Ctrl counts if it
/// went down since the last frame too, it can come back up in the same frame like any other key.
pub fn command(presses: Presses, shortcuts: Shortcuts) ?Command {
    if (!ctrl(presses)) return null;
    for (std.enums.values(Command)) |which| {
        if (presses.hasCode(shortcuts.get(which))) return which;
    }
    return null;
}

/// A key that went down since the last frame counts as held for this one, even if it's already
/// back up, so the shortest tap still lasts a frame
pub fn held(presses: Presses, bindings: Bindings) std.EnumSet(Button) {
    var buttons: std.EnumSet(Button) = .empty;
    for (std.enums.values(Button)) |button| {
        const key = bindings.get(button);
        if (rl.isKeyDown(@fromBackingInt(key)) or presses.hasCode(key)) buttons.insert(button);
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

/// The key's name, as it's printed on a US keyboard. raylib (GLFW) codes keys by where they are on
/// one, whatever the layout.
/// Whether Ctrl is down, or went down since the last frame
pub fn ctrl(presses: Presses) bool {
    return rl.isKeyDown(.left_control) or rl.isKeyDown(.right_control) or
        presses.has(.left_control) or presses.has(.right_control);
}

pub fn keyName(key: Key) []const u8 {
    if (key == wheel_up) return "Wheel up";
    if (key == wheel_down) return "Wheel down";
    for (key_names) |entry| {
        if (entry.key == key) return entry.name;
    }
    return "?";
}

const key_names = names: {
    @setEvalBranchQuota(100_000);
    const keys = @typeInfo(rl.KeyboardKey).@"enum";
    var names: [keys.field_names.len]struct { key: Key, name: []const u8 } = undefined;
    for (keys.field_names, keys.field_values, &names) |tag, value, *name| name.* = .{ .key = value, .name = nameOf(tag) };
    break :names names;
};

/// A name from raylib's for the key: the character for a letter, digit or symbol, otherwise its
/// words spelled out
fn nameOf(comptime tag: []const u8) []const u8 {
    const symbols = .{
        .{ "apostrophe", "'" }, .{ "comma", "," },         .{ "minus", "-" }, .{ "period", "." },
        .{ "slash", "/" },      .{ "semicolon", ";" },     .{ "equal", "=" }, .{ "left_bracket", "[" },
        .{ "backslash", "\\" }, .{ "right_bracket", "]" }, .{ "grave", "`" }, .{ "zero", "0" },
        .{ "one", "1" },        .{ "two", "2" },           .{ "three", "3" }, .{ "four", "4" },
        .{ "five", "5" },       .{ "six", "6" },           .{ "seven", "7" }, .{ "eight", "8" },
        .{ "nine", "9" },       .{ "kb_menu", "Menu" },
    };
    inline for (symbols) |symbol| {
        if (std.mem.eql(u8, tag, symbol[0])) return symbol[1];
    }
    if (std.mem.startsWith(u8, tag, "kp_")) {
        const rest = nameOf(tag["kp_".len..]);
        return "Keypad " ++ .{std.ascii.toLower(rest[0])} ++ rest[1..];
    }

    var name = tag[0..tag.len].*;
    name[0] = std.ascii.toUpper(name[0]);
    for (&name) |*char| {
        if (char.* == '_') char.* = ' ';
    }
    const spelled = name;
    return &spelled;
}

test "keys are named the way they're printed" {
    try std.testing.expectEqualStrings("Z", keyName(code(.z)));
    try std.testing.expectEqualStrings("Backspace", keyName(code(.backspace)));
    try std.testing.expectEqualStrings("Left shift", keyName(code(.left_shift)));
    try std.testing.expectEqualStrings("/", keyName(code(.slash)));
    try std.testing.expectEqualStrings("Keypad 7", keyName(code(.kp_7)));
    try std.testing.expectEqualStrings("Keypad enter", keyName(code(.kp_enter)));
    try std.testing.expectEqualStrings("Wheel down", keyName(wheel_down));
}
