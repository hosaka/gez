//! Gezuana, gez's mascot, on the empty screen. She's drawn on the Game Boy's pixel grid in the
//! screen's shades, so she changes with the palette the way a game does, and she comes alive in
//! her own colours while the pointer's over her.

const std = @import("std");
const cl = @import("zclay");

const Color = @import("theme.zig").Color;
const Context = @import("context.zig").Context;
const viewBox = @import("icon.zig").viewBox;

/// In her own colours, a unit to a Game Boy pixel
pub const picture = @embedFile("../resources/gezuana-pixels.svg");

/// Each of her colours and the screen's shade it's drawn in there. Her eye's white is shade 0,
/// for the screen to show through.
const colours = [_]struct { fill: []const u8, shade: u2 }{
    .{ .fill = "#f4ecd8", .shade = 0 },
    .{ .fill = "#f7a41d", .shade = 1 },
    .{ .fill = "#a6d46a", .shade = 1 },
    .{ .fill = "#5fa83a", .shade = 2 },
    .{ .fill = "#2d5a1f", .shade = 3 },
    .{ .fill = "#1e2327", .shade = 3 },
};

/// The renderer tints a picture's shapes in one colour, so each of the screen's shades 1 to 3 is
/// a picture of its own, with only her shapes in that shade filled
pub const layers: [3][:0]const u8 = .{ layer(1), layer(2), layer(3) };

/// In Game Boy pixels
const size = viewBox(picture);

/// Gezuana, `scale` units of the layout to a Game Boy pixel. Returns true when she's clicked.
pub fn gezuana(ctx: Context, id: cl.ElementId, scale: f32) bool {
    const interaction = ctx.pointer.interact(id);
    cl.UI()(.{
        .id = id,
        .layout = .{ .sizing = .{ .w = .fixed(@as(f32, @floatFromInt(size.w)) * scale), .h = .fixed(@as(f32, @floatFromInt(size.h)) * scale) } },
    })({
        if (interaction.hovered or interaction.held) {
            cl.UI()(.{ .layout = .{ .sizing = .grow }, .image = .{ .image_data = picture } })({});
        } else {
            shade(1, ctx.lcd);
        }
    });
    return interaction.clicked;
}

/// The layer for shade `which`, with the next one in it. A child as big as its parent sits right
/// over it, so the layers stack up into one picture.
fn shade(comptime which: u2, lcd: [4]Color) void {
    cl.UI()(.{
        .layout = .{ .sizing = .grow },
        .image = .{ .image_data = layers[which - 1].ptr },
        .background_color = lcd[which],
    })({
        if (which < layers.len) shade(which + 1, lcd);
    });
}

fn layer(comptime which: u2) [:0]const u8 {
    comptime {
        @setEvalBranchQuota(1_000_000);
        var svg: []const u8 = picture;
        for (colours) |colour| {
            if (colour.shade == which) continue;
            const filled = "fill=\"" ++ colour.fill ++ "\"";
            const unfilled = "fill=\"none\"";
            var replaced: [std.mem.replacementSize(u8, svg, filled, unfilled)]u8 = undefined;
            _ = std.mem.replace(u8, svg, filled, unfilled, &replaced);
            const result = replaced;
            svg = &result;
        }
        const terminated = svg[0..svg.len].* ++ [_]u8{0};
        return terminated[0..svg.len :0];
    }
}

test "every pixel of gezuana is in the layer for its colour's shade, and in no other" {
    const nanosvg = @import("../render/nanosvg.zig");
    const gpa = std.testing.allocator;
    // a pixel to a Game Boy pixel
    const whole = try nanosvg.rasterize(gpa, picture, size.w, size.h);
    defer gpa.free(whole);
    var drawn: [layers.len][]u8 = undefined;
    for (&drawn, layers) |*pixels, source| pixels.* = try nanosvg.rasterize(gpa, source, size.w, size.h);
    defer for (drawn) |pixels| gpa.free(pixels);

    for (0..whole.len / 4) |i| {
        const x = i % size.w;
        const y = i / size.w;
        const shade_there: u2 = if (whole[i * 4 + 3] == 0) 0 else for (colours) |colour| {
            const rgb = try std.fmt.parseInt(u24, colour.fill[1..], 16);
            if (std.mem.eql(u8, whole[i * 4 ..][0..3], &.{ @truncate(rgb >> 16), @truncate(rgb >> 8), @truncate(rgb) })) break colour.shade;
        } else {
            std.log.err("the pixel at {d},{d} isn't one of her colours", .{ x, y });
            return error.TestUnexpectedResult;
        };
        for (drawn, 1..) |pixels, which| {
            const in_shade = shade_there == which;
            std.testing.expectEqual(in_shade, pixels[i * 4 + 3] > 0) catch |err| {
                std.log.err("the pixel at {d},{d} is wrongly {s} shade {d}'s layer", .{ x, y, if (in_shade) "missing from" else "in", which });
                return err;
            };
        }
    }
}
