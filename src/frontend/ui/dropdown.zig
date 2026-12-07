//! A drop-down hanging below the rail button that opens it. A dropdown that edits
//! something has Cancel and Save at its foot, it edits a draft that Save keeps and
//! Cancel throws away.

const std = @import("std");
const cl = @import("zclay");

const Context = @import("context.zig").Context;
const button = @import("button.zig").button;
const ButtonSize = @import("button.zig").Size;
const Text = @import("theme.zig").Text;

/// Reset puts what the drop-down edits back as it starts in the draft, Cancel and Save are as
/// they say
pub const Choice = enum { none, reset, cancel, save };

pub const FooterIds = struct { reset: cl.ElementId, cancel: cl.ElementId, save: cl.ElementId };

/// above the rail it hangs from
pub const z_index = 100;

/// The button's edge that it lines up with, the right for the buttons on the right of the rail
pub const Side = enum { left, right };

/// how close it comes to the edges of the window's area
const window_margin = 8;
/// between a regular button and the top of what hangs from it
const gap = 10;
/// from the middle of the button to the top of what hangs from it
const below_middle = @as(f32, @floatFromInt(ButtonSize.regular.height())) / 2 + gap;
const padding = 16;
/// between its title, its body and its foot
pub const spacing = 14;

/// Declares the drop-down with its title, hanging from `anchor`, what's in it goes in the block
/// after: `dropdown.open(ctx, id, anchor, "Title", min_width, .right)({ ... })`, in its `body`
/// and then its foot. It's wider when what's in it needs it, with a bigger font, and its minimum
/// is cut short to fit in a narrow window. In one too short for it, it's the body that's cut
/// short, and it scrolls.
pub inline fn open(ctx: Context, id: cl.ElementId, anchor: cl.ElementId, title: []const u8, min_width: f32, side: Side) fn (void) void {
    const fitted_width = @min(min_width, ctx.area().width - 2 * window_margin);
    const close = cl.UI()(.{
        .id = id,
        .layout = .{
            .direction = .top_to_bottom,
            .sizing = .{ .w = .fitMinMax(.{ .min = fitted_width }), .h = .fitMinMax(.{ .max = roomBelow(ctx, anchor) }) },
            .padding = .all(padding),
            .child_gap = spacing,
        },
        .background_color = ctx.theme.background,
        .corner_radius = .all(12),
        .border = .{ .color = ctx.theme.edge, .width = .outside(1) },
        .floating = hanging(ctx, id, anchor, fitted_width, side),
    });
    cl.text(title, ctx.text(.title, ctx.theme.text));
    return close;
}

/// Declares what's in a drop-down between its title and its foot, what goes in it in the block
/// after. A floating element in it that should go out of sight with it as it scrolls is clipped
/// to the parent it's attached to.
pub inline fn body(id: cl.ElementId, direction: cl.LayoutDirection, child_gap: u16) fn (void) void {
    return cl.UI()(.{
        .id = id,
        .layout = .{ .direction = direction, .sizing = .grow, .child_gap = child_gap },
        .clip = .{ .vertical = true, .child_offset = cl.getScrollOffset() },
    });
}

/// Declares a menu of what doesn't fit on the rail, hanging from `anchor` at the end of the rail.
/// Its items go in the block after, like the drop-down's.
pub inline fn menu(ctx: Context, id: cl.ElementId, anchor: cl.ElementId) fn (void) void {
    return cl.UI()(.{
        .id = id,
        .layout = .{ .direction = .top_to_bottom, .padding = .all(4), .child_gap = 2 },
        .background_color = ctx.theme.background,
        .corner_radius = .all(8),
        .border = .{ .color = ctx.theme.edge, .width = .outside(1) },
        .floating = hanging(ctx, id, anchor, 0, .right),
    });
}

fn hanging(ctx: Context, id: cl.ElementId, anchor: cl.ElementId, min_width: f32, side: Side) cl.FloatingElementConfig {
    return .{
        .attach_to = .to_parent,
        // from the middle of the button, the rail's buttons are all lined up on theirs, so it
        // hangs as low from a small one as from a regular one
        .attach_points = switch (side) {
            .left => .{ .element = .left_top, .parent = .left_center },
            .right => .{ .element = .right_top, .parent = .right_center },
        },
        .offset = .{ .x = inside(ctx, id, anchor, min_width, side), .y = below_middle },
        .z_index = z_index,
    };
}

/// Whether what's in a drop-down fits in the window, `width` wide
pub fn fits(ctx: Context, width: f32) bool {
    return width + 2 * padding <= ctx.area().width - 2 * window_margin;
}

/// How tall it can be to stay inside the window, below `anchor` as it was in the last frame
fn roomBelow(ctx: Context, anchor: cl.ElementId) f32 {
    const anchor_data = cl.getElementData(anchor);
    if (!anchor_data.found) return std.math.floatMax(f32);
    const box = anchor_data.bounding_box;
    const area = ctx.area();
    return area.y + area.height - window_margin - (box.y + box.height / 2 + below_middle);
}

/// How far across it goes to stay inside the window, from where it'd be lined up with `anchor`.
/// Floating elements are placed after the layout, so it's from the last frame's: the anchor's
/// box, and its own width (`min_width` before it's been laid out).
fn inside(ctx: Context, id: cl.ElementId, anchor: cl.ElementId, min_width: f32, side: Side) f32 {
    const anchor_data = cl.getElementData(anchor);
    if (!anchor_data.found) return 0;
    const own = cl.getElementData(id);
    const width = if (own.found) own.bounding_box.width else min_width;
    return across(anchor_data.bounding_box, width, side, ctx.area());
}

/// In an area too narrow for it, it's the left edge that stays inside, where its title is
fn across(anchor: cl.BoundingBox, width: f32, side: Side, area: cl.BoundingBox) f32 {
    const x = switch (side) {
        .left => anchor.x,
        .right => anchor.x + anchor.width - width,
    };
    const placed = @max(area.x + window_margin, @min(x, area.x + area.width - window_margin - width));
    return placed - x;
}

test "a drop-down lined up with its button stays where it is when it's inside the window" {
    const anchor: cl.BoundingBox = .{ .x = 400, .y = 0, .width = 80, .height = 28 };
    try std.testing.expectEqual(0, across(anchor, 300, .right, wide(800)));
    try std.testing.expectEqual(0, across(anchor, 300, .left, wide(800)));
}

test "a drop-down that'd go past the edge of the window comes back inside it" {
    const anchor: cl.BoundingBox = .{ .x = 400, .y = 0, .width = 80, .height = 28 };
    // lined up on the right it'd start at -32, it moves right to the margin
    try std.testing.expectEqual(40, across(anchor, 512, .right, wide(640)));
    // lined up on the left it'd end at 912, it moves left to the margin
    try std.testing.expectEqual(-280, across(anchor, 512, .left, wide(640)));
}

test "a drop-down stays clear of what the system has over the window's edges" {
    // the window's 640 wide, with 40 on the left that's the system's
    const area: cl.BoundingBox = .{ .x = 40, .y = 0, .width = 600, .height = 480 };
    const near_left: cl.BoundingBox = .{ .x = 50, .y = 0, .width = 80, .height = 28 };
    try std.testing.expectEqual(40 + window_margin - (130 - 300), across(near_left, 300, .right, area));
    const near_right: cl.BoundingBox = .{ .x = 500, .y = 0, .width = 80, .height = 28 };
    try std.testing.expectEqual(640 - window_margin - 300 - 500, across(near_right, 300, .left, area));
}

fn wide(width: f32) cl.BoundingBox {
    return .{ .x = 0, .y = 0, .width = width, .height = 480 };
}

test "a drop-down wider than the window keeps its left edge inside" {
    const anchor: cl.BoundingBox = .{ .x = 300, .y = 0, .width = 80, .height = 28 };
    try std.testing.expectEqual(window_margin - (380 - 512), across(anchor, 512, .right, wide(400)));
    try std.testing.expectEqual(window_margin - 300, across(anchor, 512, .left, wide(400)));
}

/// Reset on the left of the drop-down's foot, Cancel and Save on the right, with a hint about
/// its keys in the middle. Reset can't be clicked when there's nothing to put back.
pub fn footer(ctx: Context, hint: ?[]const u8, can_reset: bool, ids: FooterIds) Choice {
    var choice: Choice = .none;
    cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow }, .child_gap = 8, .child_alignment = .{ .y = .center } } })({
        // the sides grow to be as wide as each other, so the hint's in the middle
        cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow } } })({
            if (button(ctx, ids.reset, "Reset", .{ .looks = ctx.theme.caution, .disabled = !can_reset })) choice = .reset;
        });
        if (hint) |text| cl.text(text, ctx.text(.small, ctx.theme.text));
        cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow }, .child_gap = 8, .child_alignment = .{ .x = .right } } })({
            if (button(ctx, ids.cancel, "Cancel", .{ .looks = ctx.theme.secondary })) choice = .cancel;
            if (button(ctx, ids.save, "Save", .{ .looks = ctx.theme.primary })) choice = .save;
        });
    });
    return choice;
}
