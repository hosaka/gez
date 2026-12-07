//! The buttons held down, from the keyboard and the first gamepad. It goes with the raylib
//! renderer, raylib only sees input for its own window.

const std = @import("std");
const builtin = @import("builtin");
const rl = @import("raylib");

const Button = @import("gez").Button;

const log = std.log.scoped(.input);
const Bindings = @import("bindings.zig").Bindings;
const Command = @import("bindings.zig").Command;
const InputMap = @import("bindings.zig").InputMap;
const Key = @import("bindings.zig").Key;
const PadBindings = @import("bindings.zig").PadBindings;
const PadButton = @import("bindings.zig").PadButton;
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

/// What Reset in the controls puts back
pub const defaults: InputMap = .{
    .bindings = default_bindings,
    .pad_bindings = default_pad_bindings,
    .shortcuts = default_shortcuts,
};

fn code(key: rl.KeyboardKey) Key {
    return @intCast(@backingInt(key));
}

/// The mouse wheel turning a notch counts as a key, with a code past raylib's MAX_KEYBOARD_KEYS
const wheel_up: Key = 512;
const wheel_down: Key = 513;

/// A key by its name in the config, raylib's and the wheel's. Its value is the key's code.
pub const NamedKey = named: {
    const keys = @typeInfo(rl.KeyboardKey).@"enum";
    var names: []const []const u8 = &.{};
    var values: []const Key = &.{};
    for (keys.field_names, keys.field_values) |name, value| {
        if (value == @backingInt(rl.KeyboardKey.null)) continue;
        names = names ++ .{name};
        values = values ++ .{@as(Key, value)};
    }
    names = names ++ .{ "wheel_up", "wheel_down" };
    values = values ++ .{ wheel_up, wheel_down };
    break :named @Enum(Key, .exhaustive, names, values[0..values.len]);
};

/// Null for a key raylib passes on without naming it
pub fn namedKey(key: Key) ?NamedKey {
    return std.enums.fromInt(NamedKey, key);
}

/// The same for the gamepad's buttons
pub const NamedPadButton = named: {
    const buttons = @typeInfo(rl.GamepadButton).@"enum";
    var names: []const []const u8 = &.{};
    var values: []const PadButton = &.{};
    for (buttons.field_names, buttons.field_values) |name, value| {
        if (value == @backingInt(rl.GamepadButton.unknown)) continue;
        names = names ++ .{name};
        values = values ++ .{@as(PadButton, value)};
    }
    break :named @Enum(PadButton, .exhaustive, names, values[0..values.len]);
};

pub fn namedPadButton(button: PadButton) ?NamedPadButton {
    return std.enums.fromInt(NamedPadButton, button);
}

/// How far the wheel's turned towards the next notch. A touchpad turns it a little at a time.
var wheel_turned: f32 = 0;

/// The face buttons where they are on the console, A on the right and B below it to the left
pub const default_pad_bindings: PadBindings = .init(.{
    .right = pad(.left_face_right),
    .left = pad(.left_face_left),
    .up = pad(.left_face_up),
    .down = pad(.left_face_down),
    .a = pad(.right_face_right),
    .b = pad(.right_face_down),
    .select = pad(.middle_left),
    .start = pad(.middle_right),
});

fn pad(button: rl.GamepadButton) PadButton {
    return @intCast(@backingInt(button));
}

/// raylib's MAX_GAMEPADS, it reads the first four joysticks
pub const max_pads = 4;

// raylib takes every joystick GLFW finds for a gamepad, and on Linux GLFW finds one in anything
// with an absolute axis, like a keyboard's media keys or a mouse. The ones GLFW has a mapping
// for, from SDL's database of them, are gamepads: raylib reads their buttons through it. In the
// browser raylib reads the Gamepad API's, which the browser has mapped already, and on Android
// the ones Android has mapped.
const glfw_mapping = builtin.os.tag != .emscripten and !builtin.abi.isAndroid();
extern fn glfwJoystickIsGamepad(jid: c_int) c_int;
extern fn glfwGetGamepadName(jid: c_int) ?[*:0]const u8;
extern fn glfwGetJoystickName(jid: c_int) ?[*:0]const u8;
extern fn glfwGetJoystickGUID(jid: c_int) ?[*:0]const u8;

fn gamepadName(jid: i32) ?[*:0]const u8 {
    return if (glfw_mapping) glfwGetGamepadName(jid) else rl.getGamepadName(jid);
}

/// What was in each of raylib's joystick slots last frame, to log what comes and goes
var slots: [max_pads]Slot = @splat(.empty);

const Slot = enum { empty, joystick, gamepad };

fn isGamepad(jid: i32) bool {
    return rl.isGamepadAvailable(jid) and (!glfw_mapping or glfwJoystickIsGamepad(jid) != 0);
}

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
/// back up, so the shortest tap still lasts a frame. Every gamepad plays, and its left stick is
/// its d-pad too.
pub fn held(presses: Presses, bindings: Bindings, pad_bindings: PadBindings) std.EnumSet(Button) {
    var buttons: std.EnumSet(Button) = .empty;
    for (std.enums.values(Button)) |button| {
        const key = bindings.get(button);
        if (rl.isKeyDown(@fromBackingInt(key)) or presses.hasCode(key)) buttons.insert(button);
    }

    for (0..max_pads) |i| {
        const jid: i32 = @intCast(i);
        if (!isGamepad(jid)) continue;
        for (std.enums.values(Button)) |button| {
            if (rl.isGamepadButtonDown(jid, @fromBackingInt(pad_bindings.get(button)))) buttons.insert(button);
        }
        const x = rl.getGamepadAxisMovement(jid, .left_x);
        const y = rl.getGamepadAxisMovement(jid, .left_y);
        if (x > stick_dead_zone) buttons.insert(.right);
        if (x < -stick_dead_zone) buttons.insert(.left);
        if (y > stick_dead_zone) buttons.insert(.down);
        if (y < -stick_dead_zone) buttons.insert(.up);
    }
    return buttons;
}

/// Whether Ctrl is down, or went down since the last frame
pub fn ctrl(presses: Presses) bool {
    return rl.isKeyDown(.left_control) or rl.isKeyDown(.right_control) or
        presses.has(.left_control) or presses.has(.right_control);
}

/// The key's name, as it's printed on a US keyboard. raylib (GLFW) codes keys by where they are on
/// one, whatever the layout.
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

/// The connected gamepads' names, from their mappings, in `buffer`
pub fn padNames(buffer: *[max_pads][]const u8) []const []const u8 {
    var count: usize = 0;
    for (0..max_pads) |i| {
        const jid: i32 = @intCast(i);
        notice(jid);
        if (!isGamepad(jid)) continue;
        buffer[count] = if (gamepadName(jid)) |name| std.mem.span(name) else "Gamepad";
        count += 1;
    }
    return buffer[0..count];
}

/// Logs a joystick that's come or gone. One that isn't a gamepad goes with its GUID, it'd want a
/// mapping for it in SDL's database to be one.
fn notice(jid: i32) void {
    const slot: Slot = if (isGamepad(jid)) .gamepad else if (rl.isGamepadAvailable(jid)) .joystick else .empty;
    const was = slots[@intCast(jid)];
    if (slot == was) return;
    slots[@intCast(jid)] = slot;
    switch (slot) {
        .gamepad => if (glfw_mapping)
            log.debug("gamepad {d}: {s} ({s})", .{ jid, cName(gamepadName(jid)), cName(glfwGetJoystickName(jid)) })
        else
            log.debug("gamepad {d}: {s}", .{ jid, cName(gamepadName(jid)) }),
        .joystick => if (glfw_mapping)
            log.debug("joystick {d}: {s} isn't a gamepad, there's no mapping for {s}", .{ jid, cName(glfwGetJoystickName(jid)), cName(glfwGetJoystickGUID(jid)) })
        else
            unreachable,
        .empty => log.debug("{t} {d} is gone", .{ was, jid }),
    }
}

fn cName(name: ?[*:0]const u8) []const u8 {
    return if (name) |n| std.mem.span(n) else "unnamed";
}

/// One of the gamepads' buttons that went down since the last frame, for a binding to take
pub fn padPressed() ?PadButton {
    for (0..max_pads) |i| {
        const jid: i32 = @intCast(i);
        if (!isGamepad(jid)) continue;
        for (pad_names) |entry| {
            if (rl.isGamepadButtonPressed(jid, entry[0])) return pad(entry[0]);
        }
    }
    return null;
}

/// The button's name by where it is on the gamepad, as the letters on them differ from one
/// maker's to another's
pub fn padButtonName(button: PadButton) []const u8 {
    for (pad_names) |entry| {
        if (pad(entry[0]) == button) return entry[1];
    }
    return "?";
}

/// raylib's (GLFW's) triggers count as buttons as well as the sticks' axes
const pad_names = [_]struct { rl.GamepadButton, []const u8 }{
    .{ .left_face_up, "D-pad up" },
    .{ .left_face_right, "D-pad right" },
    .{ .left_face_down, "D-pad down" },
    .{ .left_face_left, "D-pad left" },
    .{ .right_face_up, "Face up" },
    .{ .right_face_right, "Face right" },
    .{ .right_face_down, "Face down" },
    .{ .right_face_left, "Face left" },
    .{ .left_trigger_1, "L1" },
    .{ .left_trigger_2, "L2" },
    .{ .right_trigger_1, "R1" },
    .{ .right_trigger_2, "R2" },
    .{ .middle_left, "Select" },
    .{ .middle, "Home" },
    .{ .middle_right, "Start" },
    .{ .left_thumb, "L3" },
    .{ .right_thumb, "R3" },
};

test "gamepad buttons are named by where they are" {
    try std.testing.expectEqualStrings("D-pad left", padButtonName(pad(.left_face_left)));
    try std.testing.expectEqualStrings("Face right", padButtonName(default_pad_bindings.get(.a)));
    try std.testing.expectEqualStrings("Face down", padButtonName(default_pad_bindings.get(.b)));
    try std.testing.expectEqualStrings("R2", padButtonName(pad(.right_trigger_2)));
    try std.testing.expectEqualStrings("?", padButtonName(pad(.unknown)));
}

test "every gamepad button has a name" {
    for (std.enums.values(rl.GamepadButton)) |button| {
        if (button == .unknown) continue;
        try std.testing.expect(!std.mem.eql(u8, "?", padButtonName(pad(button))));
    }
}

test "keys and gamepad buttons go by raylib's names in the config, and the wheel by its own" {
    try std.testing.expectEqual(.x, namedKey(code(.x)));
    try std.testing.expectEqual(.kp_enter, namedKey(code(.kp_enter)));
    try std.testing.expectEqual(.wheel_down, namedKey(wheel_down));
    try std.testing.expectEqual(null, namedKey(code(.null)));
    try std.testing.expectEqual(null, namedKey(302)); // F13, GLFW has it but raylib doesn't
    try std.testing.expectEqual(wheel_up, @backingInt(NamedKey.wheel_up));
    try std.testing.expectEqual(.right_face_down, namedPadButton(pad(.right_face_down)));
    try std.testing.expectEqual(null, namedPadButton(pad(.unknown)));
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
