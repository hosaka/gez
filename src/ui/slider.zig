//! A slider over whole numbers, with a stop for each one.
//!
//! It's all layout: a row of stops with track between them, and the stop at the value is drawn
//! as the thumb. Dragging maps the pointer over the slider's box from the last frame.

const std = @import("std");
const cl = @import("zclay");

const Context = @import("context.zig").Context;
const Color = @import("theme.zig").Color;
const clear = @import("theme.zig").clear;

const thumb_size = 16;
const track_height = 4;
const tick_size = 6;

/// Sets `value` from min to max while it's dragged. The ticks float, `z_index` has to put them
/// above whatever the slider's in.
pub fn slider(ctx: Context, id: cl.ElementId, value: *u8, min: u8, max: u8, z_index: i16) void {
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
    const thumb: Color = if (interaction.hovered or interaction.held) theme.ghost.hovered.fill else theme.background;
    cl.UI()(.{
        .id = id,
        .layout = .{ .sizing = .{ .w = .grow, .h = .fixed(thumb_size) }, .child_alignment = .{ .y = .center } },
    })({
        for (@as(usize, min)..@as(usize, max) + 1) |i| {
            const stop: u8 = @intCast(i);
            const filled = stop <= value.*;
            if (stop > min) track(if (filled) theme.accent else theme.edge);
            if (stop == value.*) {
                cl.UI()(.{
                    .layout = .{ .sizing = .{ .w = .fixed(thumb_size), .h = .fixed(thumb_size) } },
                    .background_color = thumb,
                    .corner_radius = .all(thumb_size / 2),
                    .border = .{ .color = theme.accent, .width = .outside(2) },
                })({});
            } else {
                // the track carries on through the stop, out to the middle of the end ones, and
                // the tick floats over it. Next to each other the round tick's edge is thinner
                // than the track, and leaves a seam.
                const color = if (filled) theme.accent else theme.edge;
                cl.UI()(.{
                    .layout = .{ .sizing = .{ .w = .fixed(thumb_size), .h = .fixed(track_height) } },
                })({
                    track(if (stop == min) clear else color);
                    track(if (stop == max) clear else color);
                    cl.UI()(.{
                        .layout = .{ .sizing = .{ .w = .fixed(tick_size), .h = .fixed(tick_size) } },
                        .background_color = color,
                        .corner_radius = .all(tick_size / 2),
                        .floating = .{
                            .attach_to = .to_parent,
                            .attach_points = .{ .element = .center_center, .parent = .center_center },
                            .z_index = z_index,
                            .pointer_capture_mode = .passthrough,
                        },
                    })({});
                });
            }
        }
    });
}

fn track(color: Color) void {
    cl.UI()(.{
        .layout = .{ .sizing = .{ .w = .grow, .h = .fixed(track_height) } },
        .background_color = color,
    })({});
}
