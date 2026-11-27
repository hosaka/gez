const std = @import("std");
const rl = @import("raylib");
const cl = @import("zclay");

const build_options = @import("build_options");
const cli = @import("./cli.zig");
const gb = @import("./gameboy.zig");
const Ui = @import("./ui/layout.zig").Ui;
const Settings = @import("./ui/layout.zig").Settings;
const theme = @import("./ui/theme.zig");
const Renderer = @import("./render/raylib.zig").Renderer;
const audio = @import("./audio/miniaudio.zig");
const input = @import("./input/raylib.zig");

var gameboy: gb.Gameboy = undefined;
var renderer: Renderer = .{};
var ui: Ui = .{};

test {
    // zig only runs tests in files that are referenced from a test, see gameboy.zig
    _ = gb;
    _ = cli;
    _ = theme;
    _ = @import("./png.zig");
    _ = @import("./testrom.zig");
}

/// Exits with 1 for a mistake on the command line, or when the ROM can't be loaded
pub fn main(init: std.process.Init) anyerror!u8 {
    // In debug builds this is a DebugAllocator with leak checks
    const allocator = init.gpa;
    const io = init.io;

    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var stderr_buffer: [1024]u8 = undefined;
    var stderr = std.Io.File.stderr().writer(io, &stderr_buffer);
    const parsed = cli.parse(allocator, args[1..], &stderr.interface) catch |err| switch (err) {
        error.InvalidArguments => {
            try stderr.interface.flush();
            return 1;
        },
        else => |e| return e,
    };

    var stdout_buffer: [1024]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(io, &stdout_buffer);
    switch (parsed.action) {
        .load => |options| return load(allocator, io, parsed, options),
        .version => try stdout.interface.print("gez {s}\n", .{build_options.version}),
        .help => |command| try cli.printHelp(&stdout.interface, command),
    }
    try stdout.interface.flush();
    return 0;
}

/// Opens the window, with the ROM's cart in the slot and the console switched on. Without a ROM
/// the slot's empty and the console's switched off.
fn load(allocator: std.mem.Allocator, io: std.Io, args: cli.Args, options: cli.Load) !u8 {
    var cart: ?gb.Cart = null;
    defer if (cart) |*c| c.deinit();
    if (options.rom) |path| {
        const rom_buffer = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .unlimited) catch |err| {
            switch (err) {
                error.FileNotFound => std.log.err("file not found: {s}", .{path}),
                else => std.log.err("failed to read {s}: {t}", .{ path, err }),
            }
            return 1;
        };
        defer allocator.free(rom_buffer);
        std.log.debug("loaded {} bytes from the ROM", .{rom_buffer.len});

        // the cart keeps its own copy of the ROM
        cart = gb.Cart.init(allocator, rom_buffer) catch |err| {
            std.log.err("can't load {s}: {t}", .{ path, err });
            return 1;
        };
    }

    try gameboy.init(allocator);
    defer gameboy.deinit();
    if (cart) |*c| {
        try gameboy.insertCart(c);
        try gameboy.powerOn(.{ .skip_bootrom = options.skip_bootrom, .fixed = args.fixed });
    }

    // it carries on without sound if there's no device to play it on
    const sound = if (audio.init(allocator)) true else |err| no_sound: {
        std.log.warn("no sound: {t}", .{err});
        break :no_sound false;
    };
    defer if (sound) audio.deinit();

    switch (args.renderer) {
        .raylib => try runRaylib(allocator, sound),
    }
    return 0;
}

/// A window drawn by raylib, with clay's layout
fn runRaylib(allocator: std.mem.Allocator, sound: bool) !void {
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
    Renderer.routeLogging();
    rl.setConfigFlags(.{ .msaa_4x_hint = true, .window_resizable = true });
    rl.initWindow(windowWidth, windowHeight, "gez");
    defer rl.closeWindow();
    rl.setTargetFPS(60);

    for (std.enums.values(theme.Text)) |text| {
        try loadFont(@embedFile("resources/RobotoMono-Regular.ttf"), @backingInt(text), text.size());
    }
    try loadScreenTexture(gb.getScreenWidth(), gb.getScreenHeight());

    // audio volume
    var volume: ?u8 = null;
    var cursor: rl.MouseCursor = .default;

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

        // emulator tick
        const delta_sec = rl.getFrameTime();
        if (sound) gameboy.setSampleRate(audio.sampleRate());

        gameboy.setButtons(input.held());
        gameboy.tick(delta_sec);

        logSerial(&gameboy);

        if (sound) audio.queue(gameboy.audioFrames());
        gameboy.clearAudio();

        const output = ui.layout(.{
            .width = @floatFromInt(rl.getScreenWidth()),
            .picture = &gameboy.ppu,
            .screen_width = gb.getScreenWidth(),
            .screen_height = gb.getScreenHeight(),
            .cart_title = if (gameboy.insertedCart()) |cart| cart.title() else null,
            .powered = gameboy.isPoweredOn(),
            .pointer = .{
                .x = mouse_pos.x,
                .y = mouse_pos.y,
                .down = rl.isMouseButtonDown(.left),
                .pressed = rl.isMouseButtonPressed(.left),
                .released = rl.isMouseButtonReleased(.left),
            },
            .cancel = rl.isKeyPressed(.escape),
        });

        if (output.action) |action| switch (action) {
            .quit => break,
            // TODO: a file picker
            .load_rom => std.log.info("Load ROM isn't hooked up yet, pass the ROM on the command line", .{}),
        };

        const wanted_cursor: rl.MouseCursor = if (output.pointing) .pointing_hand else .default;
        if (wanted_cursor != cursor) {
            rl.setMouseCursor(wanted_cursor);
            cursor = wanted_cursor;
        }
        // Esc quits, unless the UI wants it to close something first
        rl.setExitKey(if (ui.wantsCancel()) .null else .escape);

        // a volume that's being picked plays straight away.
        const wanted_volume = ui.shown().volume;
        if (sound and wanted_volume != volume) {
            audio.setVolume(@as(f32, @floatFromInt(wanted_volume)) / Settings.max_volume);
            volume = wanted_volume;
        }

        // draw
        rl.beginDrawing();
        defer rl.endDrawing();
        renderer.draw(output.commands);

        // rl.drawFPS(0, 0);
    }
}

/// The printable ASCII, and the × in the scale
const font_codepoints = blk: {
    var codepoints: [96]i32 = undefined;
    for (codepoints[0..95], ' '..) |*codepoint, char| codepoint.* = char;
    codepoints[95] = '×';
    break :blk codepoints;
};

/// Loaded at the size it's drawn at, so text is drawn pixel for pixel
fn loadFont(file_data: ?[]const u8, font_id: u16, font_size: i32) !void {
    Renderer.fonts[font_id] = try rl.loadFontFromMemory(".ttf", file_data, font_size, &font_codepoints);
    rl.setTextureFilter(Renderer.fonts[font_id].?.texture, .bilinear);
}

fn loadScreenTexture(width: comptime_int, height: comptime_int) !void {
    const image: rl.Image = rl.genImageColor(width, height, rl.Color.blank);
    renderer.screen_texture = try rl.loadTextureFromImage(image);
    rl.unloadImage(image);
}

const serial_log = std.log.scoped(.serial);
var serial_line: [256]u8 = undefined;
var serial_len: usize = 0;

/// Logs what the ROM's sent over the serial port a line at a time, as the bytes come in over a few
/// frames. A ROM that never sends a newline still gets logged one buffer at a time.
fn logSerial(console: *gb.Gameboy) void {
    for (console.serialOutput()) |byte| {
        if (byte != '\n') {
            serial_line[serial_len] = byte;
            serial_len += 1;
        }
        if (byte == '\n' or serial_len == serial_line.len) {
            serial_log.debug("{s}", .{serial_line[0..serial_len]});
            serial_len = 0;
        }
    }
    console.clearSerial();
}
