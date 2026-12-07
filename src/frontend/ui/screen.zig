//! The Game Boy's screen in a bezel like the DMG's: small corners and one big one at the bottom
//! right, with the power LED to the left of the screen.

const std = @import("std");
const cl = @import("zclay");

const Context = @import("context.zig").Context;
const mascot = @import("mascot.zig");

pub const Screen = struct {
    /// what the renderer draws the picture from, its screen texture
    picture: *anyopaque,
    width: u16,
    height: u16,
    /// screen pixels for each Game Boy pixel
    scale: u16,
    pixel_ratio: f32,
    has_cart: bool,
    powered: bool,
    /// a file's being dragged over the window
    dropping: bool,
};

const padding_top = 20;
const padding_bottom = 28;
/// the left one has the LED in it
const padding_side = 28;
const led_size = 8;
/// between the bezel and the edges of the window, for a screen that fits it
pub const margin = 16;

/// The biggest whole scale for the Game Boy's `width` × `height` screen, in its bezel, that fits
/// in an `area` of the window. A whole scale keeps every Game Boy pixel square and the same size,
/// so there's room left around the bezel. It's never under 1, the picture would lose pixels.
pub fn fit(area: cl.Dimensions, width: u16, height: u16, pixel_ratio: f32) u16 {
    const across = (area.w - 2 * margin - 2 * padding_side) * pixel_ratio / @as(f32, @floatFromInt(width));
    const down = (area.h - 2 * margin - padding_top - padding_bottom) * pixel_ratio / @as(f32, @floatFromInt(height));
    return @intFromFloat(@max(1, @floor(@min(across, down))));
}

/// A `times` scale of the layout's, as near as it comes in whole screen pixels
pub fn atScale(times: u16, pixel_ratio: f32) u16 {
    return @intFromFloat(@max(1, @round(@as(f32, @floatFromInt(times)) * pixel_ratio)));
}

/// Returns true when gezuana's clicked on the empty screen, to open a ROM
pub fn screen(ctx: Context, s: Screen) bool {
    const unit = @as(f32, @floatFromInt(s.scale)) / s.pixel_ratio;
    const width = @as(f32, @floatFromInt(s.width)) * unit;
    const height = @as(f32, @floatFromInt(s.height)) * unit;
    // the LED sits about a third of the way down the screen, like on the DMG
    const led_top: u16 = @intFromFloat(@round(height * 0.3 - led_size / 2));

    var open_rom = false;
    cl.UI()(.{
        .id = .ID("Bezel"),
        .layout = .{ .padding = .{ .top = padding_top, .bottom = padding_bottom, .right = padding_side } },
        .background_color = ctx.theme.surface,
        .corner_radius = .{ .top_left = 8, .top_right = 8, .bottom_left = 8, .bottom_right = 40 },
        .border = .{ .color = ctx.theme.edge, .width = .outside(1) },
    })({
        cl.UI()(.{
            .layout = .{
                .sizing = .{ .w = .fixed(padding_side), .h = .grow },
                .padding = .{ .top = led_top },
                .child_alignment = .{ .x = .center },
            },
        })({
            cl.UI()(.{
                .id = .ID("PowerLed"),
                .layout = .{ .sizing = .{ .w = .fixed(led_size), .h = .fixed(led_size) } },
                .background_color = if (s.powered) ctx.theme.led else ctx.theme.edge,
                .corner_radius = .all(led_size / 2),
            })({});
        });

        if (s.has_cart) {
            cl.UI()(.{
                .id = .ID("Screen"),
                .layout = .{ .sizing = .{ .w = .fixed(width), .h = .fixed(height) } },
                // shows until the PPU draws its first frame
                .background_color = ctx.lcd[0],
                .custom = .{ .custom_data = s.picture },
            })({
                if (s.dropping) dropOverlay(ctx);
            });
        } else if (s.dropping) {
            cl.UI()(.{
                .id = .ID("Screen"),
                .layout = .{ .sizing = .{ .w = .fixed(width), .h = .fixed(height) } },
                .background_color = ctx.lcd[0],
            })({
                dropOverlay(ctx);
            });
        } else {
            cl.UI()(.{
                .id = .ID("Screen"),
                .layout = .{ .sizing = .{ .w = .fixed(width), .h = .fixed(height) }, .child_alignment = .center },
                .background_color = ctx.lcd[0],
            })({
                open_rom = mascot.gezuana(ctx, .ID("Gezuana"), unit);
            });
        }
    });
    return open_rom;
}

/// Over the screen while a file's dragged over the window: the game shows faintly through it,
/// with a place to drop the file marked out
fn dropOverlay(ctx: Context) void {
    var veil = ctx.lcd[0];
    veil[3] = 220;
    cl.UI()(.{
        .layout = .{ .sizing = .grow, .padding = .all(8) },
        .background_color = veil,
    })({
        cl.UI()(.{
            .layout = .{ .sizing = .grow, .child_alignment = .center },
            .corner_radius = .all(6),
            .border = .{ .color = ctx.lcd[2], .width = .outside(2) },
        })({
            cl.text("Drop to play", ctx.text(.body, ctx.lcd[3]));
        });
    });
}

test "a screen that fits the window is the biggest whole scale there's room for" {
    // just room for 3×, the bezel and the margins round it
    const w = 3 * 160 + 2 * padding_side + 2 * margin;
    const h = 3 * 144 + padding_top + padding_bottom + 2 * margin;
    try std.testing.expectEqual(3, fit(.{ .w = w, .h = h }, 160, 144, 1));
    try std.testing.expectEqual(3, fit(.{ .w = w + 159, .h = h + 143 }, 160, 144, 1));
    // a pixel short either way and it's 2×
    try std.testing.expectEqual(2, fit(.{ .w = w - 1, .h = h }, 160, 144, 1));
    try std.testing.expectEqual(2, fit(.{ .w = w, .h = h - 1 }, 160, 144, 1));

    // the default window, below the rail
    try std.testing.expectEqual(2, fit(.{ .w = 800, .h = 450 - 44 }, 160, 144, 1));
    // a tall, narrow tile: it's the width that runs out
    try std.testing.expectEqual(1, fit(.{ .w = 400, .h = 1000 }, 160, 144, 1));
    // fullscreen on a 1440p monitor goes past the scales there are to pick
    try std.testing.expectEqual(9, fit(.{ .w = 2560, .h = 1440 - 44 }, 160, 144, 1));
}

test "a screen that fits the window is a whole number of screen pixels to a Game Boy pixel" {
    // 2.625 screen pixels to a unit of the layout: 2× would be 5.25
    try std.testing.expectEqual(5, fit(.{ .w = 411, .h = 914 }, 160, 144, 2.625));
    try std.testing.expectEqual(5, atScale(2, 2.625));
    try std.testing.expectEqual(3, atScale(1, 2.625));
}

test "a screen that fits the window is never under 1×" {
    try std.testing.expectEqual(1, fit(.{ .w = 100, .h = 80 }, 160, 144, 1));
    try std.testing.expectEqual(1, fit(.{ .w = 0, .h = 0 }, 160, 144, 1));
}
