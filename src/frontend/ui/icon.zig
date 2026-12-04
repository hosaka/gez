//! Icons, pixel art drawn a whole number of pixels to a cell of its grid so that its edges stay
//! sharp. They're SVGs in resources/icons with no colours of their own: they're drawn from their
//! shapes in the colour they're given, so they go with the theme.
//!
//! An icon's drawn in the middle of its box, so its weight has to be in the middle of its viewBox
//! for it to look it. One that's heavier on a side has an empty column on that side, like a
//! triangle pointing right, whose weight is on its flat left side.

const std = @import("std");
const cl = @import("zclay");

const Color = @import("theme.zig").Color;

pub const Icon = enum {
    /// eject upside down, a cart going in
    insert,
    /// a cart coming out, before another can go in
    eject,
    /// on a button that opens a list to pick from
    caret,
    reset,
    volume,
    muted,
    play,
    pause,
    fast_forward,
    /// for a menu with what doesn't fit beside it
    more,

    /// The SVG, which the renderer draws, it's built into gez
    pub fn source(self: Icon) [:0]const u8 {
        return switch (self) {
            .insert => @embedFile("../resources/icons/insert.svg"),
            .eject => @embedFile("../resources/icons/eject.svg"),
            .caret => @embedFile("../resources/icons/caret.svg"),
            .reset => @embedFile("../resources/icons/reset.svg"),
            .volume => @embedFile("../resources/icons/volume.svg"),
            .muted => @embedFile("../resources/icons/muted.svg"),
            .play => @embedFile("../resources/icons/play.svg"),
            .pause => @embedFile("../resources/icons/pause.svg"),
            .fast_forward => @embedFile("../resources/icons/fast-forward.svg"),
            .more => @embedFile("../resources/icons/more.svg"),
        };
    }

    /// In cells of its grid, from its viewBox
    pub fn size(self: Icon) Size {
        return switch (self) {
            inline else => |which| comptime viewBox(which.source()),
        };
    }
};

pub const Size = struct { w: u16, h: u16 };

/// Declares the icon, `scale` pixels to a cell, in `color`
pub fn icon(which: Icon, scale: u16, color: Color) void {
    const size = which.size();
    cl.UI()(.{
        .layout = .{ .sizing = .{ .w = .fixed(@floatFromInt(size.w * scale)), .h = .fixed(@floatFromInt(size.h * scale)) } },
        .image = .{ .image_data = which.source().ptr },
        .background_color = color,
    })({});
}

/// Pixels to a cell for an icon that goes with text of `text_size`, the nearest whole number to
/// an eighth of it, so the icons are about as tall as the text's capitals
pub fn scaleFor(text_size: u16) u16 {
    return @max(1, (text_size + 4) / 8);
}

/// The width and height of the SVG's viewBox, which starts at 0 0
pub fn viewBox(comptime svg: []const u8) Size {
    @setEvalBranchQuota(10_000);
    const key = "viewBox=\"";
    const start = (std.mem.indexOf(u8, svg, key) orelse @compileError("an icon needs a viewBox")) + key.len;
    const end = start + (std.mem.indexOfScalar(u8, svg[start..], '"') orelse @compileError("an unfinished viewBox"));
    var numbers = std.mem.tokenizeScalar(u8, svg[start..end], ' ');
    var values: [4]u16 = undefined;
    for (&values) |*value| {
        value.* = std.fmt.parseInt(u16, numbers.next() orelse @compileError("a viewBox has 4 numbers"), 10) catch
            @compileError("an icon's viewBox is in whole cells");
    }
    if (values[0] != 0 or values[1] != 0) @compileError("an icon's viewBox starts at 0 0");
    return .{ .w = values[2], .h = values[3] };
}

test "icons are their viewBox's size" {
    try std.testing.expectEqual(Size{ .w = 7, .h = 7 }, Icon.insert.size());
    try std.testing.expectEqual(Size{ .w = 7, .h = 7 }, Icon.eject.size());
    try std.testing.expectEqual(Size{ .w = 5, .h = 4 }, Icon.caret.size());
    try std.testing.expectEqual(Size{ .w = 8, .h = 7 }, Icon.reset.size());
    try std.testing.expectEqual(Size{ .w = 10, .h = 7 }, Icon.volume.size());
    try std.testing.expectEqual(Size{ .w = 9, .h = 7 }, Icon.muted.size());
    try std.testing.expectEqual(Size{ .w = 5, .h = 7 }, Icon.play.size());
    try std.testing.expectEqual(Size{ .w = 5, .h = 7 }, Icon.pause.size());
    try std.testing.expectEqual(Size{ .w = 9, .h = 7 }, Icon.fast_forward.size());
}

test "icons have no colours of their own, they're drawn in the theme's" {
    for (std.enums.values(Icon)) |which| {
        const svg = which.source();
        for ([_][]const u8{ "fill", "stroke", "color", "style", "#" }) |colour| {
            if (std.mem.indexOf(u8, svg, colour) != null) {
                std.log.err("{t} has {s}", .{ which, colour });
                return error.IconHasColour;
            }
        }
    }
}

test "icons go with the text they're beside" {
    try std.testing.expectEqual(1, scaleFor(9));
    try std.testing.expectEqual(2, scaleFor(17)); // the small text at the default font size
    try std.testing.expectEqual(3, scaleFor(23));
}

test "icons look like they're in the middle of their box, their weight's within a quarter cell of it" {
    const nanosvg = @import("../render/nanosvg.zig");
    for (std.enums.values(Icon)) |which| {
        const size = which.size();
        // a pixel to a cell
        const pixels = try nanosvg.rasterize(std.testing.allocator, which.source(), size.w, size.h);
        defer std.testing.allocator.free(pixels);
        var weight: f32 = 0;
        var moment: f32 = 0;
        for (0..pixels.len / 4) |i| {
            const alpha: f32 = @floatFromInt(pixels[i * 4 + 3]);
            const x: f32 = @floatFromInt(i % size.w);
            weight += alpha;
            moment += alpha * (x + 0.5);
        }
        const middle = @as(f32, @floatFromInt(size.w)) / 2;
        std.testing.expect(@abs(moment / weight - middle) <= 0.25) catch |err| {
            std.log.err("{t}'s weight is at {d:.2} across, its middle's at {d}", .{ which, moment / weight, middle });
            return err;
        };
    }
}
