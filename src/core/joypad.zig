//! The joypad: 8 buttons wired as a 2×4 matrix, read through P1 (JOYP). Writing P1 selects which
//! row's lines are read, and a held button in a selected row pulls its line low, so 0 is pressed.
//! https://gbdev.io/pandocs/Joypad_Input.html

const std = @import("std");

pub const Joypad = @This();

/// In P1's bit order, the d-pad row first and then the buttons row
pub const Button = enum { right, left, up, down, a, b, select, start };

const SELECT_DPAD: u8 = 1 << 4;
const SELECT_BUTTONS: u8 = 1 << 5;

/// What the frontend says is held down
held: std.EnumSet(Button) = .empty,
/// P1's bits 4 and 5, a 0 selects the row. It powers on with both selected.
select: u8 = 0,

/// P1, the MMU adds the bits that always read as 1
pub fn read(self: *const Joypad) u8 {
    return self.select | self.lines();
}

/// Returns whether that requests the joypad interrupt
pub fn write(self: *Joypad, value: u8) bool {
    const before = self.lines();
    self.select = value & (SELECT_DPAD | SELECT_BUTTONS);
    return fell(before, self.lines());
}

/// Returns whether that requests the joypad interrupt. The d-pad's one rocker, so it can't be held
/// both ways at once, and a direction held both ways counts as neither.
pub fn setHeld(self: *Joypad, held: std.EnumSet(Button)) bool {
    const before = self.lines();
    self.held = held;
    for ([_][2]Button{ .{ .left, .right }, .{ .up, .down } }) |pair| {
        if (held.contains(pair[0]) and held.contains(pair[1])) {
            self.held.remove(pair[0]);
            self.held.remove(pair[1]);
        }
    }
    return fell(before, self.lines());
}

/// P1's low 4 bits, with the lines of the held buttons in the selected rows pulled low. With both
/// rows selected a line's low if either button on it is held.
fn lines(self: *const Joypad) u4 {
    var pulled: u4 = 0;
    var it = self.held.iterator();
    while (it.next()) |button| {
        const index = @backingInt(button);
        const row: u8 = if (index < 4) SELECT_DPAD else SELECT_BUTTONS;
        if (self.select & row == 0) pulled |= @as(u4, 1) << @intCast(index % 4);
    }
    return ~pulled;
}

/// The interrupt's requested when a line goes from high to low. Real buttons bounce and do it a
/// few times for a press, here it's once.
/// https://gbdev.io/pandocs/Interrupt_Sources.html#int-60--joypad-interrupt
fn fell(before: u4, after: u4) bool {
    return before & ~after != 0;
}

const testing = std.testing;

test "a selected row pulls its held buttons' lines low, both rows together, and neither reads all high" {
    var joypad: Joypad = .{};
    _ = joypad.setHeld(.initMany(&.{ .a, .down }));

    _ = joypad.write(SELECT_DPAD); // the 1 deselects it, so it's the buttons row
    try testing.expectEqual(0x1E, joypad.read()); // A is bit 0
    _ = joypad.write(SELECT_BUTTONS);
    try testing.expectEqual(0x27, joypad.read()); // down is bit 3
    _ = joypad.write(0x00);
    try testing.expectEqual(0x06, joypad.read());
    _ = joypad.write(0x30);
    try testing.expectEqual(0x3F, joypad.read());
}

test "pressing a button in a selected row requests the interrupt, and not in a row that isn't" {
    var joypad: Joypad = .{};
    _ = joypad.write(SELECT_BUTTONS); // the d-pad row

    try testing.expect(!joypad.setHeld(.initOne(.a)));
    try testing.expect(joypad.setHeld(.initMany(&.{ .a, .left })));
    try testing.expect(!joypad.setHeld(.initMany(&.{ .a, .left }))); // still held, nothing new
    try testing.expect(!joypad.setHeld(.empty)); // letting go is low to high
}

test "the d-pad can't be held both ways at once" {
    var joypad: Joypad = .{};
    _ = joypad.setHeld(.initMany(&.{ .left, .right, .up, .a }));
    try testing.expect(joypad.held.eql(.initMany(&.{ .up, .a })));
}

test "selecting a row with a button already held requests the interrupt too" {
    var joypad: Joypad = .{};
    _ = joypad.write(0x30);
    _ = joypad.setHeld(.initOne(.start));
    try testing.expect(joypad.write(SELECT_DPAD));
}
