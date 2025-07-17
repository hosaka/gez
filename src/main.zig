const std = @import("std");
const rl = @import("raylib");
const cl = @import("zclay");

const gb = @import("./gameboy.zig");
const ui = @import("./ui/layout.zig");
const render = @import("./render/raylib_clay.zig");

var gameboy: gb.Gameboy = undefined;

pub fn main() anyerror!void {
    var gpa = std.heap.DebugAllocator(.{}){};
    defer _ = gpa.deinit();

    const allocator = gpa.allocator();

    const args = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, args);

    if (args.len < 2) {
        std.debug.print("usage: gez rom\n", .{});
        return error.MissingArgument;
    }

    const filename = args[1];
    var file = std.fs.cwd().openFile(filename, .{ .mode = .read_only }) catch |err| switch (err) {
        error.FileNotFound => {
            std.debug.print("File not found: {s}", .{@errorName(err)});
            return;
        },
        else => {
            std.debug.print("Failed to read file: {s}", .{@errorName(err)});
            return;
        },
    };

    const rom_size = try file.getEndPos();
    const rom_buffer = try allocator.alloc(u8, rom_size);
    defer allocator.free(rom_buffer);
    const rom_bytes = try file.readAll(rom_buffer);
    std.debug.print("Loaded {} bytes from the ROM\n", .{rom_bytes});
    file.close();

    try gameboy.init(allocator, rom_buffer);
    defer gameboy.deinit();

    const windowWidth = 800;
    const windowHeight = 450;

    // init clay
    const min_memory_size: u32 = cl.minMemorySize();
    const memory = try allocator.alloc(u8, min_memory_size);
    defer allocator.free(memory);
    const arena: cl.Arena = cl.createArenaWithCapacityAndMemory(memory);
    _ = cl.initialize(arena, .{ .w = windowWidth, .h = windowHeight }, .{});
    cl.setMeasureTextFunction(void, {}, render.measureText);

    // init raylib
    rl.setConfigFlags(.{ .msaa_4x_hint = true, .window_resizable = true });
    rl.initWindow(windowWidth, windowHeight, "gez");
    defer rl.closeWindow();
    rl.setTargetFPS(60);

    try loadFont(@embedFile("resources/RobotoMono-Regular.ttf"), 0, 24);
    try loadScreenTexture(gb.getScreenWidth(), gb.getScreenHeight());

    while (!rl.windowShouldClose()) {
        if (rl.isKeyPressed(.d)) {
            cl.setDebugModeEnabled(!cl.isDebugModeEnabled());
        }

        const mouse_pos = rl.getMousePosition();
        cl.setPointerState(.{
            .x = mouse_pos.x,
            .y = mouse_pos.y,
        }, rl.isMouseButtonDown(.left));

        const scroll_delta = rl.getMouseWheelMoveV().multiply(.{ .x = 6, .y = 6 });
        cl.updateScrollContainers(
            false,
            .{ .x = scroll_delta.x, .y = scroll_delta.y },
            rl.getFrameTime(),
        );

        cl.setLayoutDimensions(.{
            .w = @floatFromInt(rl.getScreenWidth()),
            .h = @floatFromInt(rl.getScreenHeight()),
        });

        // tick emulator
        const delta_sec = rl.getFrameTime();
        gameboy.tick(delta_sec);

        const layout = ui.createLayout(&gameboy.ppu);

        // draw
        rl.beginDrawing();
        defer rl.endDrawing();
        try render.clayRaylibRender(layout, allocator);

        // rl.drawFPS(0, 0);
    }
}

fn loadFont(file_data: ?[]const u8, font_id: u16, font_size: i32) !void {
    render.raylib_fonts[font_id] = try rl.loadFontFromMemory(".ttf", file_data, font_size * 2, null);
    rl.setTextureFilter(render.raylib_fonts[font_id].?.texture, .bilinear);
}

fn loadScreenTexture(width: comptime_int, height: comptime_int) !void {
    const image: rl.Image = rl.genImageColor(width, height, rl.Color.blank);
    // rl.imageFormat(&image, .uncompressed_gray_alpha);
    render.screen_texture = try rl.loadTextureFromImage(image);
    rl.unloadImage(image);
}
