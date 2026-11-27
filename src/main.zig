const std = @import("std");
const rl = @import("raylib");
const cl = @import("zclay");

const gb = @import("./gameboy.zig");
const ui = @import("./ui/layout.zig");
const Renderer = @import("./render/raylib.zig").Renderer;
const audio = @import("./audio/miniaudio.zig");

var gameboy: gb.Gameboy = undefined;
var renderer: Renderer = .{};

test {
    // zig only runs tests in files that are referenced from a test, see gameboy.zig
    _ = gb;
    _ = @import("./png.zig");
    _ = @import("./testrom.zig");
}

/// Exits with 1 when the ROM can't be loaded
pub fn main(init: std.process.Init) anyerror!u8 {
    // In debug builds this is a DebugAllocator with leak checks
    const allocator = init.gpa;
    const io = init.io;

    const args = try init.minimal.args.toSlice(init.arena.allocator());

    var filename: ?[]const u8 = null;
    var options: gb.Options = .{};
    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--skip-bootrom")) {
            options.skip_bootrom = true;
        } else {
            filename = arg;
        }
    }

    const path = filename orelse {
        std.debug.print("usage: gez [--skip-bootrom] rom\n", .{});
        return 1;
    };
    const rom_buffer = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .unlimited) catch |err| {
        switch (err) {
            error.FileNotFound => std.debug.print("file not found: {s}\n", .{path}),
            else => std.debug.print("failed to read {s}: {t}\n", .{ path, err }),
        }
        return 1;
    };
    defer allocator.free(rom_buffer);
    std.debug.print("loaded {} bytes from the ROM\n", .{rom_buffer.len});

    // the cart keeps its own copy of the ROM
    var cart = gb.Cart.init(allocator, rom_buffer) catch |err| {
        std.debug.print("can't load {s}: {t}\n", .{ path, err });
        return 1;
    };
    defer cart.deinit();

    try gameboy.init(allocator);
    defer gameboy.deinit();
    try gameboy.insertCart(&cart);
    try gameboy.powerOn(options);

    // it carries on without sound if there's no device to play it on
    const sound = if (audio.init(allocator)) true else |err| no_sound: {
        std.debug.print("No sound: {t}\n", .{err});
        break :no_sound false;
    };
    defer if (sound) audio.deinit();

    const windowWidth = 800;
    const windowHeight = 450;

    // init clay
    const min_memory_size: u32 = cl.minMemorySize();
    const memory = try allocator.alloc(u8, min_memory_size);
    defer allocator.free(memory);
    const arena: cl.Arena = .init(memory);
    _ = cl.initialize(arena, .{ .w = windowWidth, .h = windowHeight }, .{});
    cl.setMeasureTextFunction(void, {}, Renderer.measureText);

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
        if (sound) gameboy.setSampleRate(audio.sampleRate());
        gameboy.tick(delta_sec);
        std.debug.print("{s}", .{gameboy.serialOutput()});
        gameboy.clearSerial();
        if (sound) audio.queue(gameboy.audioFrames());
        gameboy.clearAudio();

        const layout = ui.createLayout(&gameboy.ppu);

        // draw
        rl.beginDrawing();
        defer rl.endDrawing();
        renderer.draw(layout);

        // rl.drawFPS(0, 0);
    }
    return 0;
}

fn loadFont(file_data: ?[]const u8, font_id: u16, font_size: i32) !void {
    Renderer.fonts[font_id] = try rl.loadFontFromMemory(".ttf", file_data, font_size * 2, null);
    rl.setTextureFilter(Renderer.fonts[font_id].?.texture, .bilinear);
}

fn loadScreenTexture(width: comptime_int, height: comptime_int) !void {
    const image: rl.Image = rl.genImageColor(width, height, rl.Color.blank);
    renderer.screen_texture = try rl.loadTextureFromImage(image);
    rl.unloadImage(image);
}
