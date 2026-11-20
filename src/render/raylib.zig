const cl = @import("zclay");
const rl = @import("raylib");
const clay_raylib = @import("renderer_raylib");
const Ppu = @import("../ppu.zig").Ppu;

// pub const Renderer = @This();
// screen_texture: ?rl.Texture2D = null,

/// Fonts used for text rendering and `measureText`, indexed by clay's `font_id`.
pub const fonts = &clay_raylib.fonts;
pub const measureText = clay_raylib.measureText;

// note: we can also try using RenderTexture2D and BeginTextureMode/EndTextureMode
pub var screen_texture: ?rl.Texture2D = null;

pub fn draw(render_commands: []const cl.RenderCommand) void {
    // Hand each run of regular commands to the upstream renderer and draw our
    // `.custom` commands in between, so the draw order is kept.
    var run_start: usize = 0;
    for (render_commands, 0..) |*render_command, command_idx| {
        if (render_command.command_type != .custom) continue;
        clay_raylib.render(render_commands[run_start..command_idx]);
        drawCustom(render_command);
        run_start = command_idx + 1;
    }
    clay_raylib.render(render_commands[run_start..]);
}

fn drawCustom(render_command: *const cl.RenderCommand) void {
    const custom_data = render_command.render_data.custom.custom_data orelse return;
    const texture: rl.Texture2D = screen_texture orelse return;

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
        rl.updateTexture(texture, &ppu.framebuffer);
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
