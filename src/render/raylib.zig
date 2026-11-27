//! Draws clay's layout with raylib, with the Game Boy's screen in it.

const std = @import("std");
const cl = @import("zclay");
const rl = @import("raylib");
const clay_raylib = @import("renderer_raylib");
const Ppu = @import("../ppu.zig").Ppu;

pub const Renderer = @This();

/// Fonts used for text rendering and `measureText`, indexed by clay's `font_id`. They're
/// clay_raylib's, so they're the same for every renderer.
pub const fonts = &clay_raylib.fonts;
pub const measureText = clay_raylib.measureText;

/// The colour used for each DMG shade (indexed by `Ppu.Shade`)
const shade_colors = [4]rl.Color{
    .{ .r = 0xFF, .g = 0xFF, .b = 0xFF, .a = 0xFF }, // white
    .{ .r = 0xAA, .g = 0xAA, .b = 0xAA, .a = 0xFF }, // light
    .{ .r = 0x55, .g = 0x55, .b = 0x55, .a = 0xFF }, // dark
    .{ .r = 0x00, .g = 0x00, .b = 0x00, .a = 0xFF }, // black
};

// note: we can also try using RenderTexture2D and BeginTextureMode/EndTextureMode
screen_texture: ?rl.Texture2D = null,
/// The PPU framebuffer converted to colours, in the R8G8B8A8 layout the texture was created with
screen_pixels: [@as(usize, Ppu.ScreenWidth) * Ppu.ScreenHeight]rl.Color = undefined,

pub fn draw(self: *Renderer, render_commands: []const cl.RenderCommand) void {
    // Hand each run of regular commands to the upstream renderer and draw our
    // `.custom` commands in between, so the draw order is kept.
    var run_start: usize = 0;
    for (render_commands, 0..) |*render_command, command_idx| {
        if (render_command.command_type != .custom) continue;
        clay_raylib.render(render_commands[run_start..command_idx]);
        self.drawCustom(render_command);
        run_start = command_idx + 1;
    }
    clay_raylib.render(render_commands[run_start..]);
}

fn drawCustom(self: *Renderer, render_command: *const cl.RenderCommand) void {
    const custom_data = render_command.render_data.custom.custom_data orelse return;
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
                self.screen_pixels[y * Ppu.ScreenWidth + x] = shade_colors[@backingInt(shade)];
            }
        }
        rl.updateTexture(texture, &self.screen_pixels);
    }

    // stretch the whole texture over the element's bounding box
    const bounding_box = render_command.bounding_box;
    rl.drawTexturePro(
        texture,
        .{ .x = 0, .y = 0, .width = @floatFromInt(texture.width), .height = @floatFromInt(texture.height) },
        .{ .x = bounding_box.x, .y = bounding_box.y, .width = bounding_box.width, .height = bounding_box.height },
        .{ .x = 0, .y = 0 },
        0,
        rl.Color.white,
    );
}

const raylib_log = std.log.scoped(.raylib);

/// raylib's own messages go through `std.log` too, under the raylib scope
pub fn routeLogging() void {
    SetTraceLogCallback(&logRaylib);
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
