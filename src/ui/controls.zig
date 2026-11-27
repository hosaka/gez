//! The controls, which key plays each of the Game Boy's buttons, and the drop-down that changes
//! them. Clicking a button's key has it wait for a new one, and Esc stops it waiting.

const std = @import("std");
const cl = @import("zclay");

const Button = @import("../joypad.zig").Button;
const Bindings = @import("../input/bindings.zig").Bindings;
const Key = @import("../input/bindings.zig").Key;
const KeyName = @import("../input/bindings.zig").KeyName;
const Context = @import("context.zig").Context;
const button = @import("button.zig").button;
const dropdown = @import("dropdown.zig");
const Text = @import("theme.zig").Text;

pub const Controls = struct {
    bindings: Bindings,
    /// the button waiting for its new key, it shows … until one's pressed
    waiting: ?Button = null,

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
    const key_width = 120;

    pub fn popoverId() cl.ElementId {
        return .ID("ControlsPopover");
    }

    /// The waiting button gets the key. A key another button has already swaps with it, so no key
    /// plays two buttons.
    pub fn bind(self: *Controls, key: Key) void {
        const waiting = self.waiting orelse return;
        const old = self.bindings.get(waiting);
        for (std.enums.values(Button)) |other| {
            if (self.bindings.get(other) == key) self.bindings.set(other, old);
        }
        self.bindings.set(waiting, key);
        self.waiting = null;
    }

    /// The drop-down, editing these controls as its draft
    pub fn popover(self: *Controls, ctx: Context, key_name: KeyName) dropdown.Choice {
        var choice: dropdown.Choice = .none;
        dropdown.open(ctx, popoverId(), "Controls")({
            cl.UI()(.{ .layout = .{ .direction = .top_to_bottom, .sizing = .{ .w = .grow }, .child_gap = 4 } })({
                for (buttons, 0..) |entry, i| {
                    const which, const name = entry;
                    const waiting = self.waiting == which;
                    cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow }, .child_alignment = .{ .y = .center } } })({
                        cl.text(name, Text.body.config(ctx.theme.text));
                        cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow } } })({});
                        const key = if (waiting) "…" else key_name(self.bindings.get(which));
                        if (button(ctx, .IDI("ControlsKey", @intCast(i)), key, .{
                            .looks = ctx.theme.secondary,
                            .selected = waiting,
                            .width = key_width,
                        })) self.waiting = if (waiting) null else which;
                    });
                }
            });

            choice = dropdown.footer(ctx, "Esc clears", .ID("ControlsCancel"), .ID("ControlsSave"));
        });
        return choice;
    }
};

test "a key goes to the button that's waiting for it" {
    var controls: Controls = .{ .bindings = .initFill(0), .waiting = .a };
    controls.bindings.set(.a, 10);
    controls.bind(20);
    try std.testing.expectEqual(20, controls.bindings.get(.a));
    try std.testing.expectEqual(null, controls.waiting);
}

test "a key another button has swaps with it" {
    var controls: Controls = .{ .bindings = .initFill(0), .waiting = .a };
    controls.bindings.set(.a, 10);
    controls.bindings.set(.b, 20);
    controls.bind(20);
    try std.testing.expectEqual(20, controls.bindings.get(.a));
    try std.testing.expectEqual(10, controls.bindings.get(.b));
}

test "nothing's bound when no button's waiting" {
    var controls: Controls = .{ .bindings = .initFill(0) };
    controls.bind(20);
    try std.testing.expectEqual(0, controls.bindings.get(.a));
}
