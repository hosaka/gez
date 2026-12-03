//! The controls, which key plays each of the Game Boy's buttons and which key with Ctrl does
//! each of gez's own commands, and the drop-down that changes them. Clicking a key has it wait for
//! a new one, and Esc stops it waiting.

const std = @import("std");
const builtin = @import("builtin");
const cl = @import("zclay");

const Button = @import("../joypad.zig").Button;
const Bindings = @import("../input/bindings.zig").Bindings;
const Command = @import("../input/bindings.zig").Command;
const Key = @import("../input/bindings.zig").Key;
const KeyName = @import("../input/bindings.zig").KeyName;
const Shortcuts = @import("../input/bindings.zig").Shortcuts;
const Context = @import("context.zig").Context;
const button = @import("button.zig").button;
const dropdown = @import("dropdown.zig");
const Text = @import("theme.zig").Text;

pub const Controls = struct {
    bindings: Bindings,
    shortcuts: Shortcuts,
    /// what's waiting for its new key, it shows … until one's pressed
    waiting: ?Waiting = null,

    pub const Waiting = union(enum) {
        button: Button,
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

    pub fn popoverId() cl.ElementId {
        return .ID("ControlsPopover");
    }

    /// What the drop-down hangs from, round the rail's Controls button
    pub fn anchorId() cl.ElementId {
        return .ID("ControlsAnchor");
    }

    /// What's waiting gets the key. A key that something else in its column has already swaps
    /// with it, so no key plays two buttons or does two commands.
    pub fn bind(self: *Controls, key: Key) void {
        switch (self.waiting orelse return) {
            .button => |which| swapIn(Button, &self.bindings, which, key),
            .command => |which| swapIn(Command, &self.shortcuts, which, key),
        }
        self.waiting = null;
    }

    fn swapIn(comptime E: type, keys: *std.EnumArray(E, Key), which: E, key: Key) void {
        const old = keys.get(which);
        for (std.enums.values(E)) |other| {
            if (keys.get(other) == key) keys.set(other, old);
        }
        keys.set(which, key);
    }

    /// The drop-down, editing these controls as its draft. The Game Boy's buttons on the left,
    /// gez's own commands on the right.
    pub fn popover(self: *Controls, ctx: Context, key_name: KeyName) dropdown.Choice {
        var choice: dropdown.Choice = .none;
        dropdown.open(ctx, popoverId(), anchorId(), "Controls", width, .right)({
            cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow }, .child_gap = 24 } })({
                column()({
                    for (buttons, 0..) |entry, i| {
                        const which, const name = entry;
                        self.row(ctx, .IDI("ControlsButtonKey", @intCast(i)), name, null, .{ .button = which }, key_name(self.bindings.get(which)));
                    }
                });
                column()({
                    for (commands, 0..) |entry, i| {
                        const which, const name = entry;
                        self.row(ctx, .IDI("ControlsCommandKey", @intCast(i)), name, "Ctrl +", .{ .command = which }, key_name(self.shortcuts.get(which)));
                    }
                });
            });

            choice = dropdown.footer(ctx, "Esc clears", .ID("ControlsCancel"), .ID("ControlsSave"));
        });
        return choice;
    }

    /// A name, and the key it's on in a button that waits for a new one when it's clicked
    fn row(self: *Controls, ctx: Context, id: cl.ElementId, name: []const u8, prefix: ?[]const u8, what: Waiting, key: []const u8) void {
        const waiting = if (self.waiting) |waiting| std.meta.eql(waiting, what) else false;
        cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow }, .child_gap = 8, .child_alignment = .{ .y = .center } } })({
            cl.text(name, ctx.text(.body, ctx.theme.text));
            cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow } } })({});
            if (prefix) |text| cl.text(text, ctx.text(.small, ctx.theme.text));
            if (button(ctx, id, if (waiting) "…" else key, .{
                .looks = ctx.theme.secondary,
                .selected = waiting,
                .width = ctx.scaled(key_width),
            })) self.waiting = if (waiting) null else what;
        });
    }
};

/// The rows of one column, side by side with the other
inline fn column() fn (void) void {
    return cl.UI()(.{ .layout = .{ .direction = .top_to_bottom, .sizing = .{ .w = .grow }, .child_gap = 4 } });
}

fn testControls() Controls {
    return .{ .bindings = .initFill(0), .shortcuts = .initFill(0) };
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

test "nothing's bound when nothing's waiting" {
    var controls = testControls();
    controls.bind(20);
    try std.testing.expectEqual(0, controls.bindings.get(.a));
    try std.testing.expectEqual(0, controls.shortcuts.get(.pause));
}
