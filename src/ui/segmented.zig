//! A pill of options side by side, one of them picked. For an enum with a `label` function, an
//! option for each of its values.

const std = @import("std");
const cl = @import("zclay");

const Context = @import("context.zig").Context;
const button = @import("button.zig");

const size: button.Size = .small;
const inset = 2;

/// Sets `value` to the option that's clicked
pub fn segmented(ctx: Context, id: cl.ElementId, comptime T: type, value: *T) void {
    const height = size.height() + 2 * inset;
    cl.UI()(.{
        .id = id,
        .layout = .{ .padding = .all(inset), .child_gap = inset, .child_alignment = .{ .y = .center } },
        .corner_radius = .all(@floatFromInt(height / 2)),
        .border = .{ .color = ctx.theme.edge, .width = .outside(1) },
    })({
        for (std.enums.values(T), 0..) |option, i| {
            const picked = option == value.*;
            const option_id: cl.ElementId = .inheritedIDI("Option", id.id, @intCast(i));
            if (button.button(ctx, option_id, option.label(), .{ .looks = ctx.theme.ghost, .size = size, .selected = picked })) {
                value.* = option;
            }
        }
    });
}
