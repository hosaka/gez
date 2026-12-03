//! A pill of options side by side, one of them picked. For an enum with a `label` function, an
//! option for each of its values. Only the pill has an edge: the picked option fills in, a bit
//! in from it, and one under the pointer fills in lighter.

const std = @import("std");
const cl = @import("zclay");

const Context = @import("context.zig").Context;
const button = @import("button.zig");
const theme = @import("theme.zig");

const size: button.Size = .compact;
/// from the pill's edge to the options in it, the edge is the first pixel of it
const inset = 4;
const gap = 2;

/// Sets `value` to the option that's clicked
pub fn segmented(ctx: Context, id: cl.ElementId, comptime T: type, value: *T) void {
    const height = size.height() + 2 * inset;
    const looks = edgeless(ctx.theme.ghost);
    cl.UI()(.{
        .id = id,
        .layout = .{ .padding = .all(inset), .child_gap = gap, .child_alignment = .{ .y = .center } },
        .corner_radius = .all(@floatFromInt(height / 2)),
        .border = .{ .color = ctx.theme.edge, .width = .outside(1) },
    })({
        for (std.enums.values(T), 0..) |option, i| {
            const picked = option == value.*;
            const option_id: cl.ElementId = .inheritedIDI("Option", id.id, @intCast(i));
            if (button.button(ctx, option_id, option.label(), .{ .looks = looks, .size = size, .selected = picked })) {
                value.* = option;
            }
        }
    });
}

/// The looks with no edges, just the fills
fn edgeless(looks: theme.ButtonLooks) theme.ButtonLooks {
    var without = looks;
    inline for (.{ &without.rest, &without.hovered, &without.pressed }) |look| look.edge = theme.clear;
    return without;
}

test "the options have no edges of their own, whatever they look like" {
    const looks = edgeless(theme.Theme.light.ghost);
    try std.testing.expectEqual(theme.clear, looks.pressed.edge);
    try std.testing.expectEqual(theme.clear, looks.hovered.edge);
    try std.testing.expectEqual(theme.Theme.light.ghost.pressed.fill, looks.pressed.fill);
}
