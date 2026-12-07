//! Draws clay's layout with raylib, with the Game Boy's screen and SVG pictures in it.

const std = @import("std");
const cl = @import("zclay");
const rl = @import("raylib");
const clay_raylib = @import("renderer_raylib");
const gez = @import("gez");
const nanosvg = @import("nanosvg.zig");

pub const Renderer = @This();

const log = std.log.scoped(.render);

/// Fonts used for text rendering and `measureText`, indexed by clay's `font_id`. They're
/// clay_raylib's, so they're the same for every renderer.
pub const fonts = &clay_raylib.fonts;
pub const measureText = clay_raylib.measureText;

/// for drawing the SVGs
gpa: std.mem.Allocator,

/// The colour used for each DMG shade (indexed by `gez.Shade`), the palette's
shades: [4]rl.Color = @splat(rl.Color.white),

/// The Game Boy's screen, what the screen element in the layout points to
screen_texture: rl.Texture2D,
/// The screen converted to colours, in the R8G8B8A8 layout the texture was created with
screen_pixels: [@as(usize, gez.screen_width) * gez.screen_height]rl.Color = undefined,

/// The SVGs drawn so far, each at the sizes it's been drawn at
pictures: [max_pictures]Picture = undefined,
picture_count: usize = 0,
pixel_ratio: f32 = 1,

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

/// Once the window's open, the textures need it
pub fn init(gpa: std.mem.Allocator) !Renderer {
    const blank = rl.genImageColor(gez.screen_width, gez.screen_height, rl.Color.blank);
    defer rl.unloadImage(blank);
    return .{ .gpa = gpa, .screen_texture = try rl.loadTextureFromImage(blank) };
}

/// Before the window closes, the textures go with it, the fonts' too for the next window
pub fn deinit(self: *Renderer) void {
    self.forgetPictures();
    rl.unloadTexture(self.screen_texture);
    for (fonts) |*font| if (font.*) |loaded| {
        rl.unloadFont(loaded);
        font.* = null;
    };
}

/// The palette to draw the screen in, its shades lightest first
pub fn setPalette(self: *Renderer, shades: [4]cl.Color) void {
    for (&self.shades, shades) |*shade, color| shade.* = clay_raylib.raylibColorFromClayColor(color);
}

/// The Game Boy's screen as it is now, in the palette's shades
pub fn setScreen(self: *Renderer, screen: *const gez.Screen) void {
    for (screen, 0..) |row, y| {
        for (row, 0..) |shade, x| self.screen_pixels[y * gez.screen_width + x] = self.shades[@backingInt(shade)];
    }
    rl.updateTexture(self.screen_texture, &self.screen_pixels);
}

/// Screen pixels to a unit of the layout
pub fn pixelRatio() f32 {
    return if (rl.isWindowState(.{ .window_highdpi = true })) rl.getWindowScaleDPI().x else 1;
}

/// Rectangles, borders and text. The upstream renderer does the rest.
pub fn draw(self: *Renderer, render_commands: []const cl.RenderCommand) void {
    self.pixel_ratio = pixelRatio();
    var clips: Clips = .{ .pixel_ratio = self.pixel_ratio };
    for (render_commands) |*render_command| switch (render_command.command_type) {
        .rectangle => self.drawRectangle(render_command),
        .border => self.drawBorder(render_command),
        .text => self.drawText(render_command),
        .image => self.drawImage(render_command),
        .custom => self.drawCustom(render_command),
        .scissor_start => clips.push(self.snap(render_command.bounding_box)),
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
    pixel_ratio: f32,

    fn push(self: *Clips, rect: rl.Rectangle) void {
        const clip = if (self.depth > 0) intersection(self.stack[@min(self.depth, self.stack.len) - 1], rect) else rect;
        if (self.depth < self.stack.len) self.stack[self.depth] = clip;
        self.depth += 1;
        self.scissor(clip);
    }

    fn pop(self: *Clips) void {
        self.depth -|= 1;
        if (self.depth == 0) {
            rl.endScissorMode();
        } else {
            self.scissor(self.stack[@min(self.depth, self.stack.len) - 1]);
        }
    }

    fn scissor(self: *const Clips, rect: rl.Rectangle) void {
        if (self.pixel_ratio == 1) {
            return rl.beginScissorMode(@intFromFloat(rect.x), @intFromFloat(rect.y), @intFromFloat(rect.width), @intFromFloat(rect.height));
        }
        // raylib's is in whole units of the layout, which cut into a clip in screen pixels
        rl.gl.rlDrawRenderBatchActive();
        rl.gl.rlEnableScissorTest();
        const x: i32 = @intFromFloat(@round(rect.x * self.pixel_ratio));
        const y: i32 = @intFromFloat(@round(rect.y * self.pixel_ratio));
        const width: i32 = @intFromFloat(@round(rect.width * self.pixel_ratio));
        const height: i32 = @intFromFloat(@round(rect.height * self.pixel_ratio));
        rl.gl.rlScissor(x, rl.getRenderHeight() - y - height, width, height);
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

/// The bounding box out to whole screen pixels, so that edges are sharp and the Game Boy's pixels
/// are all the same size
fn snap(self: *const Renderer, box: cl.BoundingBox) rl.Rectangle {
    const x = self.toPixel(box.x);
    const y = self.toPixel(box.y);
    return .{ .x = x, .y = y, .width = self.toPixel(box.x + box.width) - x, .height = self.toPixel(box.y + box.height) - y };
}

fn toPixel(self: *const Renderer, at: f32) f32 {
    return @round(at * self.pixel_ratio) / self.pixel_ratio;
}

fn lineWidth(self: *const Renderer, width: u16) f32 {
    if (width == 0) return 0;
    return @max(1, @round(@as(f32, @floatFromInt(width)) * self.pixel_ratio)) / self.pixel_ratio;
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

fn drawRectangle(self: *const Renderer, render_command: *const cl.RenderCommand) void {
    const config = render_command.render_data.rectangle;
    if (config.background_color[3] == 0) return;
    fillRectangle(self.snap(render_command.bounding_box), config.corner_radius, clay_raylib.raylibColorFromClayColor(config.background_color));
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

fn drawBorder(self: *const Renderer, render_command: *const cl.RenderCommand) void {
    const config = render_command.render_data.border;
    if (config.color[3] == 0) return;
    const color = clay_raylib.raylibColorFromClayColor(config.color);
    const rect = self.snap(render_command.bounding_box);
    const r = fitRadii(config.corner_radius, rect);
    const top = self.lineWidth(config.width.top);
    const bottom = self.lineWidth(config.width.bottom);
    const left = self.lineWidth(config.width.left);
    const right = self.lineWidth(config.width.right);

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
fn drawText(self: *const Renderer, render_command: *const cl.RenderCommand) void {
    const config = render_command.render_data.text;
    const font = fontFromId(config.font_id);
    const text = config.string_contents.chars[0..@intCast(config.string_contents.length)];
    const font_size: f32 = @floatFromInt(config.font_size);
    const scale = font_size / @as(f32, @floatFromInt(font.baseSize));
    const letter_spacing: f32 = @floatFromInt(config.letter_spacing);
    const color = clay_raylib.raylibColorFromClayColor(config.text_color);
    const box = self.snap(render_command.bounding_box);

    var x = box.x;
    var utf8 = std.unicode.Utf8View.initUnchecked(text).iterator();
    while (utf8.nextCodepoint()) |codepoint| {
        if (codepoint != ' ' and codepoint != '\t') {
            rl.drawTextCodepoint(font, codepoint, .{ .x = self.toPixel(x), .y = box.y }, font_size, color);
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
    const rect = self.snap(render_command.bounding_box);
    // pixel for pixel, it's drawn at its size in screen pixels
    const width = @round(rect.width * self.pixel_ratio);
    const height = @round(rect.height * self.pixel_ratio);
    if (width < 1 or height < 1) return;
    // clay's way of saying there's no colour
    const tinted = !std.mem.eql(f32, &config.background_color, &.{ 0, 0, 0, 0 });
    const texture = self.picture(source, @intFromFloat(width), @intFromFloat(height), tinted) orelse return;
    const tint = if (tinted) clay_raylib.raylibColorFromClayColor(config.background_color) else rl.Color.white;
    rl.drawTexturePro(texture, .{ .x = 0, .y = 0, .width = width, .height = height }, rect, .{ .x = 0, .y = 0 }, 0, tint);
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

fn drawCustom(self: *const Renderer, render_command: *const cl.RenderCommand) void {
    const custom = render_command.render_data.custom;
    const rect = self.snap(render_command.bounding_box);
    if (custom.background_color[3] > 0) {
        rl.drawRectangleRec(rect, clay_raylib.raylibColorFromClayColor(custom.background_color));
    }

    const custom_data = custom.custom_data orelse return;
    const texture: *const rl.Texture2D = @ptrCast(@alignCast(custom_data));

    // stretch the whole texture over the element's bounding box
    rl.drawTexturePro(
        texture.*,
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
