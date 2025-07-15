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
    defer file.close();

    const rom_size = try file.getEndPos();
    const rom_buffer = try allocator.alloc(u8, rom_size);
    defer allocator.free(rom_buffer);
    const rom_bytes = try file.readAll(rom_buffer);
    std.debug.print("Loaded {} bytes from the ROM\n", .{rom_bytes});

    // const rom_buffer = try allocator.alloc(u8, 255);
    try gameboy.init(allocator, rom_buffer);
    defer gameboy.deinit();

    // ignore ppu for now
    gameboy.run();

    const screenWidth = 800;
    const screenHeight = 450;

    // init clay
    const min_memory_size: u32 = cl.minMemorySize();
    const memory = try allocator.alloc(u8, min_memory_size);
    defer allocator.free(memory);
    const arena: cl.Arena = cl.createArenaWithCapacityAndMemory(memory);
    _ = cl.initialize(arena, .{ .w = screenWidth, .h = screenHeight }, .{});
    cl.setMeasureTextFunction(void, {}, render.measureText);

    // init raylib
    rl.setConfigFlags(.{ .msaa_4x_hint = true, .window_resizable = true });
    rl.initWindow(screenWidth, screenHeight, "gez");
    defer rl.closeWindow();
    rl.setTargetFPS(120);

    try loadFont(@embedFile("resources/RobotoMono-Regular.ttf"), 0, 24);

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

        // const delta_time = rl.getFrameTime();
        // gameboy.tick();

        const layout = ui.createLayout(&gameboy.ppu);

        // draw
        rl.beginDrawing();
        defer rl.endDrawing();
        try render.clayRaylibRender(layout, allocator);
    }
}

fn loadFont(file_data: ?[]const u8, font_id: u16, font_size: i32) !void {
    render.raylib_fonts[font_id] = try rl.loadFontFromMemory(".ttf", file_data, font_size * 2, null);
    rl.setTextureFilter(render.raylib_fonts[font_id].?.texture, .bilinear);
}
