//! Draws clay's layout with raylib, with the Game Boy's screen and SVG pictures in it.

const std = @import("std");
const cl = @import("zclay");
const rl = @import("raylib");
const clay_raylib = @import("renderer_raylib");
const Ppu = @import("../ppu.zig").Ppu;
const nanosvg = @import("nanosvg.zig");

pub const Renderer = @This();

const log = std.log.scoped(.render);

/// Fonts used for text rendering and `measureText`, indexed by clay's `font_id`. They're
/// clay_raylib's, so they're the same for every renderer.
pub const fonts = &clay_raylib.fonts;
pub const measureText = clay_raylib.measureText;

/// for drawing the SVGs
gpa: std.mem.Allocator,

/// The colour used for each DMG shade (indexed by `Ppu.Shade`), the palette's
shades: [4]rl.Color = @splat(rl.Color.white),

// note: we can also try using RenderTexture2D and BeginTextureMode/EndTextureMode
screen_texture: ?rl.Texture2D = null,
/// The PPU framebuffer converted to colours, in the R8G8B8A8 layout the texture was created with
screen_pixels: [@as(usize, Ppu.ScreenWidth) * Ppu.ScreenHeight]rl.Color = undefined,

/// The SVGs drawn so far, each at the sizes it's been drawn at
pictures: [max_pictures]Picture = undefined,
picture_count: usize = 0,

/// An SVG drawn at a size, as a texture
const Picture = struct {
    source: [*:0]const u8,
    width: u32,
    height: u32,
    /// drawn from its shapes alone, in white, to be tinted
    shape_only: bool,
    /// null for one that couldn't be drawn, so it isn't tried again every frame
    texture: ?rl.Texture2D,
};

/// A few for each icon, more than enough while the font size settles. Past that they're all
/// drawn again.
const max_pictures = 32;

pub fn init(gpa: std.mem.Allocator) Renderer {
    return .{ .gpa = gpa };
}

/// Before the window closes, the textures go with it
pub fn deinit(self: *Renderer) void {
    self.forgetPictures();
    if (self.screen_texture) |texture| rl.unloadTexture(texture);
    self.screen_texture = null;
}

/// The palette to draw the screen in, its shades lightest first
pub fn setPalette(self: *Renderer, shades: [4]cl.Color) void {
    for (&self.shades, shades) |*shade, color| shade.* = clay_raylib.raylibColorFromClayColor(color);
}

/// Rectangles, borders and text. The upstream renderer does the rest.
pub fn draw(self: *Renderer, render_commands: []const cl.RenderCommand) void {
    var clips: Clips = .{};
    for (render_commands) |*render_command| switch (render_command.command_type) {
        .rectangle => drawRectangle(render_command),
        .border => drawBorder(render_command),
        .text => drawText(render_command),
        .image => self.drawImage(render_command),
        .custom => self.drawCustom(render_command),
        .scissor_start => clips.push(snap(render_command.bounding_box)),
        .scissor_end => clips.pop(),
        else => clay_raylib.render(render_command[0..1]),
    };
}

/// Clipping inside clipping, like a scrolling list with rows that clip their own text. raylib
/// only has the one scissor rectangle, so a clip inside another is cut down to the outer one, and
/// the outer one comes back when it ends.
const Clips = struct {
    stack: [16]rl.Rectangle = undefined,
    depth: usize = 0,

    fn push(self: *Clips, rect: rl.Rectangle) void {
        const clip = if (self.depth > 0) intersection(self.stack[@min(self.depth, self.stack.len) - 1], rect) else rect;
        if (self.depth < self.stack.len) self.stack[self.depth] = clip;
        self.depth += 1;
        scissor(clip);
    }

    fn pop(self: *Clips) void {
        self.depth -|= 1;
        if (self.depth == 0) {
            rl.endScissorMode();
        } else {
            scissor(self.stack[@min(self.depth, self.stack.len) - 1]);
        }
    }

    fn scissor(rect: rl.Rectangle) void {
        rl.beginScissorMode(@intFromFloat(rect.x), @intFromFloat(rect.y), @intFromFloat(rect.width), @intFromFloat(rect.height));
    }

    fn intersection(a: rl.Rectangle, b: rl.Rectangle) rl.Rectangle {
        const x = @max(a.x, b.x);
        const y = @max(a.y, b.y);
        return .{
            .x = x,
            .y = y,
            .width = @max(0, @min(a.x + a.width, b.x + b.width) - x),
            .height = @max(0, @min(a.y + a.height, b.y + b.height) - y),
        };
    }
};

/// The bounding box out to whole pixels, so that edges are sharp and the screen's pixels are
/// all the same size
fn snap(box: cl.BoundingBox) rl.Rectangle {
    const x = @round(box.x);
    const y = @round(box.y);
    return .{ .x = x, .y = y, .width = @round(box.x + box.width) - x, .height = @round(box.y + box.height) - y };
}

/// Corner radii that fit in the rectangle
fn fitRadii(radii: cl.CornerRadius, rect: rl.Rectangle) cl.CornerRadius {
    const most = @min(rect.width, rect.height) / 2;
    return .{
        .top_left = @round(@min(radii.top_left, most)),
        .top_right = @round(@min(radii.top_right, most)),
        .bottom_left = @round(@min(radii.bottom_left, most)),
        .bottom_right = @round(@min(radii.bottom_right, most)),
    };
}

fn cornerSegments(radius: f32) usize {
    return std.math.clamp(@as(usize, @intFromFloat(@ceil(radius / 2))), 2, max_corner_segments);
}
const max_corner_segments = 16;

fn drawRectangle(render_command: *const cl.RenderCommand) void {
    const config = render_command.render_data.rectangle;
    if (config.background_color[3] == 0) return;
    fillRectangle(snap(render_command.bounding_box), config.corner_radius, clay_raylib.raylibColorFromClayColor(config.background_color));
}

fn fillRectangle(rect: rl.Rectangle, radii: cl.CornerRadius, color: rl.Color) void {
    const r = fitRadii(radii, rect);
    if (r.top_left == 0 and r.top_right == 0 and r.bottom_left == 0 and r.bottom_right == 0) {
        rl.drawRectangleRec(rect, color);
        return;
    }

    // a triangle fan from the middle, round the outline counter-clockwise as it looks on the
    // screen: down the left side, along the bottom, up the right side, back along the top
    const corners = [4]struct { x: f32, y: f32, radius: f32, from: f32 }{
        .{ .x = rect.x + r.top_left, .y = rect.y + r.top_left, .radius = r.top_left, .from = 270 },
        .{ .x = rect.x + r.bottom_left, .y = rect.y + rect.height - r.bottom_left, .radius = r.bottom_left, .from = 180 },
        .{ .x = rect.x + rect.width - r.bottom_right, .y = rect.y + rect.height - r.bottom_right, .radius = r.bottom_right, .from = 90 },
        .{ .x = rect.x + rect.width - r.top_right, .y = rect.y + r.top_right, .radius = r.top_right, .from = 0 },
    };
    var points: [2 + 4 * (max_corner_segments + 1)]rl.Vector2 = undefined;
    points[0] = .{ .x = rect.x + rect.width / 2, .y = rect.y + rect.height / 2 };
    var count: usize = 1;
    for (corners) |corner| {
        const segments = if (corner.radius == 0) 0 else cornerSegments(corner.radius);
        for (0..segments + 1) |step| {
            const angle = std.math.degreesToRadians(corner.from - 90 * @as(f32, @floatFromInt(step)) / @as(f32, @floatFromInt(@max(segments, 1))));
            points[count] = .{ .x = corner.x + @cos(angle) * corner.radius, .y = corner.y + @sin(angle) * corner.radius };
            count += 1;
        }
    }
    points[count] = points[1];
    count += 1;
    rl.drawTriangleFan(points[0..count], color);
}

fn drawBorder(render_command: *const cl.RenderCommand) void {
    const config = render_command.render_data.border;
    if (config.color[3] == 0) return;
    const color = clay_raylib.raylibColorFromClayColor(config.color);
    const rect = snap(render_command.bounding_box);
    const r = fitRadii(config.corner_radius, rect);
    const top: f32 = @floatFromInt(config.width.top);
    const bottom: f32 = @floatFromInt(config.width.bottom);
    const left: f32 = @floatFromInt(config.width.left);
    const right: f32 = @floatFromInt(config.width.right);

    // the straight sides between the corners
    if (top > 0) rl.drawRectangleRec(.{ .x = rect.x + r.top_left, .y = rect.y, .width = rect.width - r.top_left - r.top_right, .height = top }, color);
    if (bottom > 0) rl.drawRectangleRec(.{ .x = rect.x + r.bottom_left, .y = rect.y + rect.height - bottom, .width = rect.width - r.bottom_left - r.bottom_right, .height = bottom }, color);
    if (left > 0) rl.drawRectangleRec(.{ .x = rect.x, .y = rect.y + r.top_left, .width = left, .height = rect.height - r.top_left - r.bottom_left }, color);
    if (right > 0) rl.drawRectangleRec(.{ .x = rect.x + rect.width - right, .y = rect.y + r.top_right, .width = right, .height = rect.height - r.top_right - r.bottom_right }, color);

    // and the corners round them, angles go clockwise on the screen from the right
    const corners = [4]struct { x: f32, y: f32, radius: f32, width: f32, from: f32 }{
        .{ .x = rect.x + r.top_left, .y = rect.y + r.top_left, .radius = r.top_left, .width = @max(top, left), .from = 180 },
        .{ .x = rect.x + rect.width - r.top_right, .y = rect.y + r.top_right, .radius = r.top_right, .width = @max(top, right), .from = 270 },
        .{ .x = rect.x + rect.width - r.bottom_right, .y = rect.y + rect.height - r.bottom_right, .radius = r.bottom_right, .width = @max(bottom, right), .from = 0 },
        .{ .x = rect.x + r.bottom_left, .y = rect.y + rect.height - r.bottom_left, .radius = r.bottom_left, .width = @max(bottom, left), .from = 90 },
    };
    for (corners) |corner| {
        if (corner.radius == 0 or corner.width == 0) continue;
        rl.drawRing(
            .{ .x = corner.x, .y = corner.y },
            @max(0, corner.radius - corner.width),
            corner.radius,
            corner.from,
            corner.from + 90,
            @intCast(cornerSegments(corner.radius)),
            color,
        );
    }
}

/// Like the upstream renderer's, from a whole pixel. Each font's loaded at the size it's used,
/// so the glyphs land on the pixels they were rasterized for.
fn drawText(render_command: *const cl.RenderCommand) void {
    const config = render_command.render_data.text;
    const font = fontFromId(config.font_id);
    const text = config.string_contents.chars[0..@intCast(config.string_contents.length)];
    const font_size: f32 = @floatFromInt(config.font_size);
    const scale = font_size / @as(f32, @floatFromInt(font.baseSize));
    const letter_spacing: f32 = @floatFromInt(config.letter_spacing);
    const color = clay_raylib.raylibColorFromClayColor(config.text_color);
    const box = snap(render_command.bounding_box);

    var x = box.x;
    var utf8 = std.unicode.Utf8View.initUnchecked(text).iterator();
    while (utf8.nextCodepoint()) |codepoint| {
        if (codepoint != ' ' and codepoint != '\t') {
            rl.drawTextCodepoint(font, codepoint, .{ .x = @round(x), .y = box.y }, font_size, color);
        }
        const index: usize = @intCast(rl.getGlyphIndex(font, codepoint));
        const advance: f32 = if (font.glyphs[index].advanceX != 0) @floatFromInt(font.glyphs[index].advanceX) else font.recs[index].width;
        x += advance * scale + letter_spacing;
    }
}

/// An image's data is its SVG's source, ending in a 0. With a colour it's drawn in that colour
/// from its shapes alone, like an icon, without one in its own colours.
fn drawImage(self: *Renderer, render_command: *const cl.RenderCommand) void {
    const config = render_command.render_data.image;
    const source: [*:0]const u8 = @ptrCast(config.image_data orelse return);
    const rect = snap(render_command.bounding_box);
    if (rect.width < 1 or rect.height < 1) return;
    // clay's way of saying there's no colour
    const tinted = !std.mem.eql(f32, &config.background_color, &.{ 0, 0, 0, 0 });
    const texture = self.picture(source, @intFromFloat(rect.width), @intFromFloat(rect.height), tinted) orelse return;
    const tint = if (tinted) clay_raylib.raylibColorFromClayColor(config.background_color) else rl.Color.white;
    // pixel for pixel, it's drawn at its size
    rl.drawTextureV(texture, .{ .x = rect.x, .y = rect.y }, tint);
}

/// The SVG drawn at the size, drawing it the first time it's that size
fn picture(self: *Renderer, source: [*:0]const u8, width: u32, height: u32, shape_only: bool) ?rl.Texture2D {
    for (self.pictures[0..self.picture_count]) |drawn| {
        if (drawn.source == source and drawn.width == width and drawn.height == height and drawn.shape_only == shape_only) return drawn.texture;
    }
    if (self.picture_count == self.pictures.len) self.forgetPictures();
    const texture = drawSvg(self.gpa, std.mem.span(source), width, height, shape_only) catch |err| missing: {
        log.err("can't draw an SVG at {d}×{d}: {t}", .{ width, height, err });
        break :missing null;
    };
    self.pictures[self.picture_count] = .{ .source = source, .width = width, .height = height, .shape_only = shape_only, .texture = texture };
    self.picture_count += 1;
    return texture;
}

fn forgetPictures(self: *Renderer) void {
    for (self.pictures[0..self.picture_count]) |drawn| {
        if (drawn.texture) |texture| rl.unloadTexture(texture);
    }
    self.picture_count = 0;
}

fn drawSvg(gpa: std.mem.Allocator, source: []const u8, width: u32, height: u32, shape_only: bool) !rl.Texture2D {
    const pixels = try nanosvg.rasterize(gpa, source, width, height);
    defer gpa.free(pixels);
    // white, for the tint to colour
    if (shape_only) {
        var i: usize = 0;
        while (i < pixels.len) : (i += 4) @memset(pixels[i..][0..3], 255);
    }
    return rl.loadTextureFromImage(.{
        .data = pixels.ptr,
        .width = @intCast(width),
        .height = @intCast(height),
        .mipmaps = 1,
        .format = .uncompressed_r8g8b8a8,
    });
}

fn fontFromId(font_id: u16) rl.Font {
    if (font_id < fonts.len) if (fonts[font_id]) |font| return font;
    return rl.getFontDefault() catch @panic("raylib's default font is missing, load a font into `fonts`");
}

fn drawCustom(self: *Renderer, render_command: *const cl.RenderCommand) void {
    const custom = render_command.render_data.custom;
    const rect = snap(render_command.bounding_box);
    if (custom.background_color[3] > 0) {
        rl.drawRectangleRec(rect, clay_raylib.raylibColorFromClayColor(custom.background_color));
    }

    const custom_data = custom.custom_data orelse return;
    const texture: rl.Texture2D = self.screen_texture orelse return;

    const ppu: *Ppu = @ptrCast(@alignCast(custom_data));
    if (ppu.isEnabled()) {
        // checkerboard
        // const width: comptime_int = Ppu.ScreenWidth;
        // const height: comptime_int = Ppu.ScreenHeight;
        // var pixels: [width * height]u32 = undefined;
        // for (&pixels, 0..) |*px, pixel_idx| {
        //     const x = pixel_idx % width;
        //     const y = pixel_idx / width;
        //     const is_dark = ((x / 8) + (y / 8)) % 2 == 0;
        //     px.* = if (is_dark) 0xFF202020 else 0xFFFFFFFF; // dark gray / white
        // }
        //
        for (ppu.framebuffer, 0..) |row, y| {
            for (row, 0..) |shade, x| {
                self.screen_pixels[y * Ppu.ScreenWidth + x] = self.shades[@backingInt(shade)];
            }
        }
        rl.updateTexture(texture, &self.screen_pixels);
    }

    // stretch the whole texture over the element's bounding box
    rl.drawTexturePro(
        texture,
        .{ .x = 0, .y = 0, .width = @floatFromInt(texture.width), .height = @floatFromInt(texture.height) },
        rect,
        .{ .x = 0, .y = 0 },
        0,
        rl.Color.white,
    );
}

const raylib_log = std.log.scoped(.raylib);

/// raylib's own messages go through `std.log` too, under the raylib scope
pub fn routeLogging(level: std.log.Level) void {
    SetTraceLogCallback(&logRaylib);
    rl.setTraceLogLevel(switch (level) {
        .debug => .debug,
        .info => .info,
        .warn => .warning,
        .err => .err,
    });
}

// raylib-zig leaves this one out because of the callback's va_list. It only passes through to
// vsnprintf, and on the platforms raylib runs on a va_list argument is a pointer underneath.
extern fn SetTraceLogCallback(callback: *const fn (c_int, [*:0]const u8, *anyopaque) callconv(.c) void) void;
extern "c" fn vsnprintf(buf: [*]u8, len: usize, format: [*:0]const u8, args: *anyopaque) c_int;

fn logRaylib(level: c_int, format: [*:0]const u8, args: *anyopaque) callconv(.c) void {
    var buf: [1024]u8 = undefined;
    const written = vsnprintf(&buf, buf.len, format, args);
    if (written < 0) return;
    const text = buf[0..@min(@as(usize, @intCast(written)), buf.len - 1)]; // it's cut short if it's longer
    switch (@as(rl.TraceLogLevel, @fromBackingInt(@intCast(level)))) {
        .trace, .debug => raylib_log.debug("{s}", .{text}),
        .info => raylib_log.info("{s}", .{text}),
        .warning => raylib_log.warn("{s}", .{text}),
        .err, .fatal => raylib_log.err("{s}", .{text}),
        .all, .none => {},
    }
}
