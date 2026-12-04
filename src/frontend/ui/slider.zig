//! A slider over whole numbers.
//!
//! It's all layout: the track is a segment from each number to the next, sharing out the width,
//! and the thumb (and a tick for each number, if there aren't many) floats over the ends of them.
//! Dragging maps the pointer over the slider's box from the last frame.

const std = @import("std");
const cl = @import("zclay");

const Context = @import("context.zig").Context;
const Color = @import("theme.zig").Color;

const thumb_size = 16;
const track_height = 4;
const tick_size = 6;

pub const Options = struct {
    /// what the thumb and ticks float at, it has to put them above whatever the slider's in.
    /// The thumb goes one above.
    z_index: i16,
    /// a tick for each number, for a slider with a few of them
    ticks: bool = false,
};

/// Sets `value` from min to max while it's dragged
pub fn slider(ctx: Context, id: cl.ElementId, value: *u8, min: u8, max: u8, options: Options) void {
    std.debug.assert(min < max);
    const interaction = ctx.pointer.interact(id);
    if (interaction.held) {
        const data = cl.getElementData(id);
        if (data.found and data.bounding_box.width > thumb_size) {
            const box = data.bounding_box;
            const along = (ctx.pointer.state.x - box.x - thumb_size / 2) / (box.width - thumb_size);
            const steps: f32 = @floatFromInt(max - min);
            value.* = min + @as(u8, @intFromFloat(@round(std.math.clamp(along, 0, 1) * steps)));
        }
    }

    const theme = ctx.theme;
    const thumb_fill: Color = if (interaction.hovered or interaction.held) theme.ghost.hovered.fill else theme.background;
    cl.UI()(.{
        .id = id,
        .layout = .{
            .sizing = .{ .w = .grow, .h = .fixed(thumb_size) },
            // the thumb's centre goes all the way to the ends of the track
            .padding = .axes(0, thumb_size / 2),
            .child_alignment = .{ .y = .center },
        },
    })({
        for (@as(usize, min)..max) |i| {
            const from: u8 = @intCast(i);
            const last = from + 1 == max;
            cl.UI()(.{
                .layout = .{ .sizing = .{ .w = .grow, .h = .fixed(track_height) } },
                .background_color = if (from < value.*) theme.accent else theme.edge,
            })({
                if (options.ticks) tick(ctx, from <= value.*, .left_center, options.z_index);
                if (from == value.*) thumb(ctx, thumb_fill, .left_center, options.z_index + 1);
                if (last and options.ticks) tick(ctx, max <= value.*, .right_center, options.z_index);
                if (last and max == value.*) thumb(ctx, thumb_fill, .right_center, options.z_index + 1);
            });
        }
    });
}

/// Floats centred on one end of the segment it's in, out of sight with it in a drop-down that's
/// scrolled. The pointer goes through to the slider.
fn floatAt(at: cl.FloatingAttachPointType, z_index: i16) cl.FloatingElementConfig {
    return .{
        .attach_to = .to_parent,
        .attach_points = .{ .element = .center_center, .parent = at },
        .z_index = z_index,
        .pointer_capture_mode = .passthrough,
        .clip_to = .to_attached_parent,
    };
}

fn tick(ctx: Context, filled: bool, at: cl.FloatingAttachPointType, z_index: i16) void {
    cl.UI()(.{
        .layout = .{ .sizing = .{ .w = .fixed(tick_size), .h = .fixed(tick_size) } },
        .background_color = if (filled) ctx.theme.accent else ctx.theme.edge,
        .corner_radius = .all(tick_size / 2),
        .floating = floatAt(at, z_index),
    })({});
}

fn thumb(ctx: Context, fill: Color, at: cl.FloatingAttachPointType, z_index: i16) void {
    cl.UI()(.{
        .layout = .{ .sizing = .{ .w = .fixed(thumb_size), .h = .fixed(thumb_size) } },
        .background_color = fill,
        .corner_radius = .all(thumb_size / 2),
        .border = .{ .color = ctx.theme.accent, .width = .outside(2) },
        .floating = floatAt(at, z_index),
    })({});
}
