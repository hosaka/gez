//! The controls, which key or gamepad button plays each of the Game Boy's buttons and which key
//! with Ctrl does each of gez's own commands, and the drop-down that changes them. Clicking a key
//! has it wait for a new one, and Esc stops it waiting.

const std = @import("std");
const builtin = @import("builtin");
const cl = @import("zclay");

const Button = @import("gez").Button;
const Bindings = @import("../input/bindings.zig").Bindings;
const Command = @import("../input/bindings.zig").Command;
const InputMap = @import("../input/bindings.zig").InputMap;
const Key = @import("../input/bindings.zig").Key;
const KeyName = @import("../input/bindings.zig").KeyName;
const PadBindings = @import("../input/bindings.zig").PadBindings;
const PadButton = @import("../input/bindings.zig").PadButton;
const PadButtonName = @import("../input/bindings.zig").PadButtonName;
const Shortcuts = @import("../input/bindings.zig").Shortcuts;
const Context = @import("context.zig").Context;
const button = @import("button.zig").button;
const buttonWidth = @import("button.zig").buttonWidth;
const pickerButton = @import("button.zig").pickerButton;
const pickerLabelRoom = @import("button.zig").pickerLabelRoom;
const dropdown = @import("dropdown.zig");
const ellipsis = @import("ellipsis.zig");
const Text = @import("theme.zig").Text;

pub const Controls = @This();

bindings: Bindings,
pad_bindings: PadBindings,
shortcuts: Shortcuts,
/// whose buttons play the Game Boy's in the drop-down, gez's commands are only on keys
device: Device = .keyboard,
/// Quit's shortcut is only listed where there's something to quit
can_quit: bool = true,
/// whether the list of devices is showing, under the Device button
device_list_open: bool = false,
/// what's waiting for its new key, it shows … until one's pressed
waiting: ?Waiting = null,
/// the connected gamepads' names, for the list of devices
pads_label: [128]u8 = undefined,
/// the device on its button, cut short to fit
device_label: [64]u8 = undefined,

/// Every gamepad plays with the same buttons, they're mapped to the same layout
pub const Device = enum {
    keyboard,
    gamepad,

    pub fn label(self: Device) []const u8 {
        return switch (self) {
            .keyboard => "Keyboard",
            .gamepad => "Gamepad",
        };
    }
};

pub const Waiting = union(enum) {
    /// for a key
    button: Button,
    /// for a gamepad button
    pad_button: Button,
    command: Command,
};

/// in the order the drop-down lists them
const buttons = [_]struct { Button, []const u8 }{
    .{ .up, "Up" },
    .{ .down, "Down" },
    .{ .left, "Left" },
    .{ .right, "Right" },
    .{ .a, "A" },
    .{ .b, "B" },
    .{ .select, "Select" },
    .{ .start, "Start" },
};
/// clay's debug view is only there in debug builds
const commands = [_]struct { Command, []const u8 }{
    .{ .open_rom, "Open ROM" },
    .{ .pause, "Pause" },
    .{ .fast_forward, "Fast forward" },
    .{ .mute, "Mute" },
    .{ .reset, "Reset" },
    .{ .save_state, "Save state" },
    .{ .load_state, "Load state" },
    .{ .quit, "Quit" },
    .{ .scale_up, "Scale up" },
    .{ .scale_down, "Scale down" },
} ++ if (builtin.mode == .debug) .{.{ Command.debug, "Debug" }} else .{};

const width = 512;
/// at the default font size, it's wider with a bigger one so a long key's name fits
const key_width = 120;
/// the Game Boy's buttons' and the Device button above them, wide enough for a gamepad's
/// name like "Xbox Controller", so the drop-down doesn't change size with the device
const button_key_width = 208;
const command_prefix = "Ctrl +";
const row_gap = 8;
const column_gap = 24;

pub fn popoverId() cl.ElementId {
    return .ID("ControlsPopover");
}

/// What's waiting gets the key. A key that something else in its column has already swaps
/// with it, so no key plays two buttons or does two commands.
pub fn bind(self: *Controls, key: Key) void {
    switch (self.waiting orelse return) {
        .button => |which| swapIn(Button, Key, &self.bindings, which, key),
        .command => |which| swapIn(Command, Key, &self.shortcuts, which, key),
        .pad_button => return,
    }
    self.waiting = null;
}

/// The Game Boy button that's waiting for a gamepad button gets it, swapping like a key
pub fn bindPad(self: *Controls, pad_button: PadButton) void {
    switch (self.waiting orelse return) {
        .pad_button => |which| swapIn(Button, PadButton, &self.pad_bindings, which, pad_button),
        .button, .command => return,
    }
    self.waiting = null;
}

fn swapIn(comptime E: type, comptime K: type, keys: *std.EnumArray(E, K), which: E, key: K) void {
    const old = keys.get(which);
    for (std.enums.values(E)) |other| {
        if (keys.get(other) == key) keys.set(other, old);
    }
    keys.set(which, key);
}

/// Every key and gamepad button back where they start, in the draft
pub fn reset(self: *Controls, defaults: InputMap) void {
    self.bindings = defaults.bindings;
    self.pad_bindings = defaults.pad_bindings;
    self.shortcuts = defaults.shortcuts;
    self.waiting = null;
}

fn isDefault(self: *const Controls, defaults: InputMap) bool {
    return std.meta.eql(self.bindings, defaults.bindings) and
        std.meta.eql(self.pad_bindings, defaults.pad_bindings) and
        std.meta.eql(self.shortcuts, defaults.shortcuts);
}

/// The drop-down, editing these controls as its draft. The Game Boy's buttons on the left,
/// on the keyboard or the gamepad, and gez's own commands on the right, or below them in a
/// narrow window. Reset puts back `defaults`. It hangs from `anchor`, round the button that
/// opened it.
pub fn popover(self: *Controls, ctx: Context, anchor: cl.ElementId, names: Names, pads: []const []const u8, defaults: InputMap) dropdown.Choice {
    var choice: dropdown.Choice = .none;
    // a click anywhere else closes the list of devices
    if (self.device_list_open and ctx.pointer.state.pressed and
        !cl.pointerOver(deviceListId()) and !cl.pointerOver(deviceButtonId())) self.device_list_open = false;

    const gamepad = self.padsName(pads);
    const side_by_side = self.sideBySide(ctx, names);
    dropdown.open(ctx, popoverId(), anchor, "Controls", .{ .min_width = width, .side = .right, .fits_below = true })({
        // in a window too short for them they scroll, between the title and the foot
        cl.UI()(.{
            .id = rowsId(),
            .layout = .{
                .direction = if (side_by_side) .left_to_right else .top_to_bottom,
                .sizing = .grow,
                .child_gap = column_gap,
            },
            .clip = .{ .vertical = true, .child_offset = cl.getScrollOffset() },
        })({
            column()({
                self.devicePicker(ctx, gamepad);
                for (buttons, 0..) |entry, i| {
                    const which, const name = entry;
                    const key = self.buttonKey(names, which);
                    switch (self.device) {
                        .keyboard => self.row(ctx, .IDI("ControlsButtonKey", @intCast(i)), name, null, .{ .button = which }, key, button_key_width),
                        .gamepad => self.row(ctx, .IDI("ControlsPadButton", @intCast(i)), name, null, .{ .pad_button = which }, key, button_key_width),
                    }
                }
            });
            column()({
                for (commands, 0..) |entry, i| {
                    const which, const name = entry;
                    if (!self.lists(which)) continue;
                    self.row(ctx, .IDI("ControlsCommandKey", @intCast(i)), name, command_prefix, .{ .command = which }, names.key(self.shortcuts.get(which)), key_width);
                }
            });
        });

        const hint = if (self.device == .gamepad and pads.len == 0) "No gamepad connected" else "Esc clears";
        choice = dropdown.footer(ctx, hint, !self.isDefault(defaults), .{
            .reset = resetId(),
            .cancel = .ID("ControlsCancel"),
            .save = .ID("ControlsSave"),
        });
        if (choice == .reset) self.reset(defaults);
    });
    return choice;
}

/// What the backend calls its keys and gamepad buttons
pub const Names = struct {
    key: KeyName,
    pad_button: PadButtonName,
};

pub fn resetId() cl.ElementId {
    return .ID("ControlsReset");
}

pub fn rowsId() cl.ElementId {
    return .ID("ControlsRows");
}

/// What's on the Game Boy's button, on the device that's showing
fn buttonKey(self: *const Controls, names: Names, which: Button) []const u8 {
    return switch (self.device) {
        .keyboard => names.key(self.bindings.get(which)),
        .gamepad => names.pad_button(self.pad_bindings.get(which)),
    };
}

fn lists(self: *const Controls, which: Command) bool {
    return which != .quit or self.can_quit;
}

/// Whether the window's wide enough for the columns side by side, from how wide their rows are
/// before they're laid out
fn sideBySide(self: *const Controls, ctx: Context, names: Names) bool {
    var buttons_column = rowWidth(ctx, "Device", null, "", button_key_width);
    for (buttons) |entry| {
        const which, const name = entry;
        buttons_column = @max(buttons_column, rowWidth(ctx, name, null, self.buttonKey(names, which), button_key_width));
    }
    var commands_column: f32 = 0;
    for (commands) |entry| {
        const which, const name = entry;
        if (!self.lists(which)) continue;
        commands_column = @max(commands_column, rowWidth(ctx, name, command_prefix, names.key(self.shortcuts.get(which)), key_width));
    }
    return dropdown.fits(ctx, buttons_column + column_gap + commands_column);
}

pub fn deviceButtonId() cl.ElementId {
    return .ID("ControlsDevice");
}

/// The list of devices, hanging below its button
pub fn deviceListId() cl.ElementId {
    return .ID("ControlsDeviceList");
}

pub fn deviceOptionId(device: Device) cl.ElementId {
    return .IDI("ControlsDeviceOption", @backingInt(device));
}

/// The gamepads by name, "Gamepad" while there isn't one
fn padsName(self: *Controls, pads: []const []const u8) []const u8 {
    if (pads.len == 0) return Device.gamepad.label();
    var writer: std.Io.Writer = .fixed(&self.pads_label);
    for (pads, 0..) |name, i| {
        if (i > 0) writer.writeAll(", ") catch break;
        writer.writeAll(name) catch break;
    }
    return writer.buffered();
}

/// "Device", and a button with the one whose buttons are showing that opens the list of
/// them. `gamepad` is what the gamepad's called.
fn devicePicker(self: *Controls, ctx: Context, gamepad: []const u8) void {
    const shown = self.device;
    cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow }, .child_gap = row_gap, .child_alignment = .{ .y = .center } } })({
        cl.text("Device", ctx.text(.body, ctx.theme.text));
        cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow } } })({});
        // the list hangs off this
        cl.UI()(.{})({
            const min_width = ctx.scaled(button_key_width);
            var config = ctx.text(.body, ctx.theme.text);
            const name = deviceName(self.device, gamepad);
            const label = ellipsis.fit(ctx.measure_text, &config, name, pickerLabelRoom(ctx, .regular, min_width), &self.device_label);
            if (pickerButton(ctx, deviceButtonId(), label, .{
                .looks = ctx.theme.secondary,
                .selected = self.device_list_open,
                .width = min_width,
            })) self.device_list_open = !self.device_list_open;
            if (self.device_list_open) self.deviceList(ctx, gamepad, min_width);
        });
    });
    // what was waiting is the other device's
    if (self.device != shown) self.waiting = null;
}

/// The devices, hanging over the drop-down below the Device button, the one that's showing
/// picked. It's wider than the button when a gamepad's name doesn't fit on it.
fn deviceList(self: *Controls, ctx: Context, gamepad: []const u8, min_width: f32) void {
    cl.UI()(.{
        .id = deviceListId(),
        .layout = .{
            .direction = .top_to_bottom,
            .sizing = .{ .w = .fitMinMax(.{ .min = min_width }) },
            .padding = .all(4),
            .child_gap = 2,
        },
        .background_color = ctx.theme.background,
        .corner_radius = .all(8),
        .border = .{ .color = ctx.theme.edge, .width = .outside(1) },
        .floating = .{
            .attach_to = .to_parent,
            .attach_points = .{ .element = .left_top, .parent = .left_bottom },
            .offset = .{ .x = 0, .y = 4 },
            .z_index = dropdown.z_index + 1,
        },
    })({
        for (std.enums.values(Device)) |device| {
            if (button(ctx, deviceOptionId(device), deviceName(device, gamepad), .{
                .looks = ctx.theme.ghost,
                .selected = device == self.device,
                .width = min_width - 8,
            })) {
                self.device = device;
                self.device_list_open = false;
            }
        }
    });
}

fn deviceName(device: Device, gamepad: []const u8) []const u8 {
    return switch (device) {
        .keyboard => Device.keyboard.label(),
        .gamepad => gamepad,
    };
}

/// A name, and the key it's on in a button that waits for a new one when it's clicked
fn row(self: *Controls, ctx: Context, id: cl.ElementId, name: []const u8, prefix: ?[]const u8, what: Waiting, key: []const u8, min_width: f32) void {
    const waiting = if (self.waiting) |waiting| std.meta.eql(waiting, what) else false;
    cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow }, .child_gap = row_gap, .child_alignment = .{ .y = .center } } })({
        cl.text(name, ctx.text(.body, ctx.theme.text));
        cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow } } })({});
        if (prefix) |text| cl.text(text, ctx.text(.small, ctx.theme.text));
        if (button(ctx, id, if (waiting) "…" else key, .{
            .looks = ctx.theme.secondary,
            .selected = waiting,
            .width = ctx.scaled(min_width),
        })) self.waiting = if (waiting) null else what;
    });
}

/// How wide `row` lays a row out
fn rowWidth(ctx: Context, name: []const u8, prefix: ?[]const u8, key: []const u8, min_width: f32) f32 {
    var body = ctx.text(.body, ctx.theme.text);
    // a gap either side of the space between the name and the key
    var row_width = ctx.measure_text(name, &body, {}).w + 2 * row_gap;
    if (prefix) |text| {
        var small = ctx.text(.small, ctx.theme.text);
        row_width += ctx.measure_text(text, &small, {}).w + row_gap;
    }
    return row_width + @max(ctx.scaled(min_width), buttonWidth(ctx, key, .regular));
}

/// The rows of one column, side by side with the other or above it
inline fn column() fn (void) void {
    return cl.UI()(.{ .layout = .{ .direction = .top_to_bottom, .sizing = .{ .w = .grow }, .child_gap = 4 } });
}

fn testControls() Controls {
    return .{ .bindings = .initFill(0), .pad_bindings = .initFill(0), .shortcuts = .initFill(0) };
}

test "a key goes to the button that's waiting for it" {
    var controls = testControls();
    controls.bindings.set(.a, 10);
    controls.waiting = .{ .button = .a };
    controls.bind(20);
    try std.testing.expectEqual(20, controls.bindings.get(.a));
    try std.testing.expectEqual(null, controls.waiting);
}

test "a key another button has swaps with it" {
    var controls = testControls();
    controls.bindings.set(.a, 10);
    controls.bindings.set(.b, 20);
    controls.waiting = .{ .button = .a };
    controls.bind(20);
    try std.testing.expectEqual(20, controls.bindings.get(.a));
    try std.testing.expectEqual(10, controls.bindings.get(.b));
}

test "a command swaps keys with another command, but not with a button" {
    var controls = testControls();
    controls.bindings.set(.start, 30);
    controls.shortcuts.set(.pause, 10);
    controls.shortcuts.set(.reset, 30);
    controls.waiting = .{ .command = .pause };
    controls.bind(30);
    try std.testing.expectEqual(30, controls.shortcuts.get(.pause));
    try std.testing.expectEqual(10, controls.shortcuts.get(.reset));
    try std.testing.expectEqual(30, controls.bindings.get(.start));
}

test "a gamepad button goes to the button that's waiting for it, and swaps with one that has it" {
    var controls = testControls();
    controls.pad_bindings.set(.a, 6);
    controls.pad_bindings.set(.b, 7);
    controls.waiting = .{ .pad_button = .a };
    controls.bindPad(7);
    try std.testing.expectEqual(7, controls.pad_bindings.get(.a));
    try std.testing.expectEqual(6, controls.pad_bindings.get(.b));
    try std.testing.expectEqual(null, controls.waiting);
}

test "a key doesn't go to a button waiting for a gamepad button, or the other way round" {
    var controls = testControls();
    controls.waiting = .{ .pad_button = .a };
    controls.bind(20);
    try std.testing.expectEqual(0, controls.bindings.get(.a));
    try std.testing.expect(controls.waiting != null);

    controls.waiting = .{ .button = .a };
    controls.bindPad(7);
    try std.testing.expectEqual(0, controls.pad_bindings.get(.a));
    try std.testing.expect(controls.waiting != null);
}

test "nothing's bound when nothing's waiting" {
    var controls = testControls();
    controls.bind(20);
    try std.testing.expectEqual(0, controls.bindings.get(.a));
    try std.testing.expectEqual(0, controls.shortcuts.get(.pause));
}
