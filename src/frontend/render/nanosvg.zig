//! SVG pictures into pixels, with nanosvg. It draws shapes, paths, transforms and gradients, but
//! not patterns, clip paths, masks or text.

const std = @import("std");

/// Draws the SVG `source` over `width` × `height` pixels, as big as fits keeping its shape, in the
/// middle. The pixels are RGBA with straight alpha, a row after another, the caller's to free.
/// A picture drawn on a grid of whole units comes out with sharp edges when `width` and `height`
/// are whole multiples of its size.
pub fn rasterize(gpa: std.mem.Allocator, source: []const u8, width: u32, height: u32) ![]u8 {
    // nanosvg writes over what it parses
    const text = try gpa.dupeSentinel(u8, source, 0);
    defer gpa.free(text);
    const image = nsvgParse(text.ptr, "px", 96) orelse return error.OutOfMemory;
    defer nsvgDelete(image);
    if (!(image.width > 0 and image.height > 0)) return error.NoSize;

    const rasterizer = nsvgCreateRasterizer() orelse return error.OutOfMemory;
    defer nsvgDeleteRasterizer(rasterizer);
    const pixels = try gpa.alloc(u8, @as(usize, width) * height * 4);
    errdefer gpa.free(pixels);

    const w: f32 = @floatFromInt(width);
    const h: f32 = @floatFromInt(height);
    const scale = @min(w / image.width, h / image.height);
    // from a whole pixel, so the grid's edges land on the pixels' edges
    const x = @round((w - image.width * scale) / 2);
    const y = @round((h - image.height * scale) / 2);
    nsvgRasterize(rasterizer, image, x, y, scale, pixels.ptr, @intCast(width), @intCast(height), @intCast(width * 4));
    return pixels;
}

// nanosvg.h and nanosvgrast.h, only what's used. NSVGimage starts with its size.
const NsvgImage = extern struct {
    width: f32,
    height: f32,
    shapes: ?*anyopaque,
};
const NsvgRasterizer = opaque {};

extern fn nsvgParse(input: [*:0]u8, units: [*:0]const u8, dpi: f32) ?*NsvgImage;
extern fn nsvgDelete(image: *NsvgImage) void;
extern fn nsvgCreateRasterizer() ?*NsvgRasterizer;
extern fn nsvgRasterize(r: *NsvgRasterizer, image: *NsvgImage, tx: f32, ty: f32, scale: f32, dst: [*]u8, w: c_int, h: c_int, stride: c_int) void;
extern fn nsvgDeleteRasterizer(r: *NsvgRasterizer) void;

/// The pixels' alpha, row by row
fn alphas(pixels: []const u8, buffer: []u8) []const u8 {
    for (buffer[0 .. pixels.len / 4], 0..) |*alpha, i| alpha.* = pixels[i * 4 + 3];
    return buffer[0 .. pixels.len / 4];
}

test "a picture on a grid of whole units has sharp edges at a whole scale" {
    const gpa = std.testing.allocator;
    // a 2×2 grid with its top left and bottom right filled, drawn 3 pixels to a unit
    const source =
        \\<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 2 2">
        \\  <rect x="0" y="0" width="1" height="1"/><rect x="1" y="1" width="1" height="1"/>
        \\</svg>
    ;
    const pixels = try rasterize(gpa, source, 6, 6);
    defer gpa.free(pixels);
    var buffer: [36]u8 = undefined;
    const filled: u8 = 255;
    const expected = [_]u8{
        filled, filled, filled, 0,      0,      0,
        filled, filled, filled, 0,      0,      0,
        filled, filled, filled, 0,      0,      0,
        0,      0,      0,      filled, filled, filled,
        0,      0,      0,      filled, filled, filled,
        0,      0,      0,      filled, filled, filled,
    };
    try std.testing.expectEqualSlices(u8, &expected, alphas(pixels, &buffer));
}

test "a picture keeps its shape, in the middle of pixels that aren't" {
    const gpa = std.testing.allocator;
    const source =
        \\<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1 2"><rect width="1" height="2"/></svg>
    ;
    const pixels = try rasterize(gpa, source, 4, 2);
    defer gpa.free(pixels);
    var buffer: [8]u8 = undefined;
    // 1 pixel wide and 2 high, 1.5 pixels in rounded to 2
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 255, 0, 0, 0, 255, 0 }, alphas(pixels, &buffer));
}

test "what isn't an SVG has no size" {
    try std.testing.expectError(error.NoSize, rasterize(std.testing.allocator, "not a picture", 4, 4));
}
