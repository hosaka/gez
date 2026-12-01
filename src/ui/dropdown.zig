//! A drop-down hanging below the rail button that opens it, right edges lined up, with Cancel and
//! Save at its foot. What it edits is a draft, that Save keeps and Cancel throws away.

const cl = @import("zclay");

const Context = @import("context.zig").Context;
const button = @import("button.zig").button;
const Text = @import("theme.zig").Text;

pub const Choice = enum { none, cancel, save };

/// above the rail it hangs from
pub const z_index = 100;

/// Declares the drop-down with its title, what's in it goes in the block after:
/// `dropdown.open(ctx, id, "Title", min_width)({ ... })`. It's wider when what's in it needs it,
/// with a bigger font.
pub inline fn open(ctx: Context, id: cl.ElementId, title: []const u8, min_width: f32) fn (void) void {
    const close = cl.UI()(.{
        .id = id,
        .layout = .{
            .direction = .top_to_bottom,
            .sizing = .{ .w = .fitMinMax(.{ .min = min_width }) },
            .padding = .all(16),
            .child_gap = 14,
        },
        .background_color = ctx.theme.background,
        .corner_radius = .all(12),
        .border = .{ .color = ctx.theme.edge, .width = .outside(1) },
        .floating = .{
            .attach_to = .to_parent,
            .attach_points = .{ .element = .right_top, .parent = .right_bottom },
            .offset = .{ .x = 0, .y = 10 },
            .z_index = z_index,
        },
    });
    cl.text(title, ctx.text(.title, ctx.theme.text));
    return close;
}

/// Cancel and Save, at the drop-down's foot, with a hint about its keys next to them
pub fn footer(ctx: Context, hint: ?[]const u8, cancel_id: cl.ElementId, save_id: cl.ElementId) Choice {
    var choice: Choice = .none;
    cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow }, .child_gap = 8, .child_alignment = .{ .y = .center } } })({
        if (hint) |text| cl.text(text, ctx.text(.small, ctx.theme.text));
        cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow } } })({});
        if (button(ctx, cancel_id, "Cancel", .{ .looks = ctx.theme.secondary })) choice = .cancel;
        if (button(ctx, save_id, "Save", .{ .looks = ctx.theme.primary })) choice = .save;
    });
    return choice;
}
