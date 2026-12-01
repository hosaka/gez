const std = @import("std");
const builtin = @import("builtin");
const rl = @import("raylib");
const cl = @import("zclay");

const build_options = @import("build_options");
const cli = @import("./cli.zig");
const gb = @import("./gameboy.zig");
const ui = @import("./ui.zig");
const Renderer = @import("./render/raylib.zig").Renderer;
const audio = @import("./audio/miniaudio.zig");
const input = @import("./input/raylib.zig");
const Resources = @import("./resources.zig");

var gameboy: gb.Gameboy = undefined;
var renderer: Renderer = .{};
var interface: ui.Ui = .{ .bindings = input.default_bindings, .shortcuts = input.default_shortcuts };

test {
    // zig only runs tests in files that are referenced from a test, see gameboy.zig
    _ = gb;
    _ = cli;
    _ = ui;
    _ = input;
    _ = Resources;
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
    // the cart outlives the console it's in
    var slot: Slot = .{ .options = .{ .skip_bootrom = options.skip_bootrom, .fixed = args.fixed } };
    defer slot.deinit();
    try gameboy.init(allocator);
    defer gameboy.deinit();
    if (options.rom) |path| slot.load(allocator, io, path) catch |err| {
        std.log.err("can't load {s}: {s}", .{ path, whyNot(err) });
        return 1;
    };

    // it carries on without sound if there's no device to play it on
    const sound = if (audio.init(allocator)) true else |err| no_sound: {
        std.log.warn("no sound: {t}", .{err});
        break :no_sound false;
    };
    defer if (sound) audio.deinit();

    switch (args.renderer) {
        .raylib => try runRaylib(allocator, io, sound, &slot),
    }
    return 0;
}

/// The cart in the console's slot. Loading a ROM swaps it for a new one.
const Slot = struct {
    cart: ?gb.Cart = null,
    /// what the console's switched on with
    options: gb.Gameboy.Options,

    fn deinit(self: *Slot) void {
        if (self.cart) |*cart| cart.deinit();
    }

    /// Switches the console off and on again with the same cart in it, like the power switch.
    /// A cart with a battery keeps its RAM.
    fn reset(self: *Slot) !void {
        if (self.cart == null) return;
        gameboy.powerOff();
        try gameboy.powerOn(self.options);
    }

    /// Switches the console off, swaps the cart for one with the ROM at `path`, and switches it
    /// back on. A ROM that can't be loaded leaves the console as it was.
    fn load(self: *Slot, allocator: std.mem.Allocator, io: std.Io, path: []const u8) !void {
        const rom = try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .unlimited);
        defer allocator.free(rom);
        std.log.debug("loaded {} bytes from {s}", .{ rom.len, path });
        // the cart keeps its own copy of the ROM
        const cart = try gb.Cart.init(allocator, rom);

        gameboy.powerOff();
        _ = gameboy.ejectCart() catch unreachable; // it's switched off
        if (self.cart) |*old| old.deinit();
        self.cart = cart;
        gameboy.insertCart(&self.cart.?) catch unreachable; // switched off, and the slot's empty
        try gameboy.powerOn(self.options);
    }
};

/// Why a ROM couldn't be loaded, in words
fn whyNot(err: anyerror) []const u8 {
    return switch (err) {
        error.FileNotFound => "it isn't there",
        error.IsDir => "it's a folder",
        error.AccessDenied, error.PermissionDenied => "it can't be read",
        error.RomTooSmall => "it's too small to be a ROM",
        error.UnsupportedCartridge => "its cartridge type isn't supported yet",
        else => @errorName(err),
    };
}

/// Loads the ROM in place of the running one, and says why not when it can't
fn openRom(allocator: std.mem.Allocator, io: std.Io, slot: *Slot, path: []const u8) bool {
    slot.load(allocator, io, path) catch |err| {
        std.log.err("can't load {s}: {s}", .{ path, whyNot(err) });
        interface.notify(rl.getTime(), "Can't load {s}, {s}", .{ std.fs.path.basename(path), whyNot(err) });
        return false;
    };
    return true;
}

/// A window drawn by raylib, with clay's layout
fn runRaylib(allocator: std.mem.Allocator, io: std.Io, sound: bool, slot: *Slot) !void {
    const windowWidth = 800;
    const windowHeight = 450;

    // init clay
    const min_memory_size: u32 = cl.minMemorySize();
    const memory = try allocator.alloc(u8, min_memory_size);
    defer allocator.free(memory);
    const arena: cl.Arena = .init(memory);
    _ = cl.initialize(arena, .{ .w = windowWidth, .h = windowHeight }, .{ .error_handler_function = logClayError });
    cl.setMeasureTextFunction(void, {}, Renderer.measureText);

    // init raylib
    Renderer.routeLogging();
    rl.setConfigFlags(.{ .msaa_4x_hint = true, .window_resizable = true });
    rl.initWindow(windowWidth, windowHeight, "gez");
    defer rl.closeWindow();
    rl.setTargetFPS(60);
    rl.setExitKey(.null);

    try loadScreenTexture(gb.getScreenWidth(), gb.getScreenHeight());

    // the ROM picker starts out next to gez itself, and its resources are there too
    const start_directory = std.process.executableDirPathAlloc(io, allocator) catch try allocator.dupe(u8, ".");
    defer allocator.free(start_directory);
    var resources: Resources = try .find(allocator, start_directory);
    defer resources.deinit(allocator);
    const fonts = resources.fonts(allocator, io) catch |err| fonts: {
        std.log.warn("can't list the fonts in {s}: {t}", .{ resources.dir, err });
        break :fonts &.{};
    };
    defer Resources.freeFonts(allocator, fonts);
    interface.fonts = fonts;
    defer interface.deinit(allocator);

    var font: LoadedFont = .{};
    defer if (font.data) |data| allocator.free(data);
    font.use(allocator, io, resources, interface.font());

    // audio volume
    var volume: ?f32 = null;
    var cursor: rl.MouseCursor = .default;
    // stopped on the frame it's showing
    var paused = false;

    while (!rl.windowShouldClose()) {
        // taken once a frame, for both the Game Boy and the UI
        const presses: input.Presses = .take();

        // gez's own keys, but not while a control's waiting to take whatever key comes next
        if (!interface.waitingForKey()) if (input.command(presses, interface.shortcuts)) |command| switch (command) {
            .pause => paused = !paused,
            .reset => {
                slot.reset() catch |err| interface.notify(rl.getTime(), "Can't reset, {t}", .{err});
                paused = false;
            },
            .quit => break,
            .scale_up => interface.rescale(.up),
            .scale_down => interface.rescale(.down),
            .debug => if (builtin.mode == .debug) cl.setDebugModeEnabled(!cl.isDebugModeEnabled()),
        };

        const mouse_pos = rl.getMousePosition();
        cl.setPointerState(.{
            .x = mouse_pos.x,
            .y = mouse_pos.y,
        }, rl.isMouseButtonDown(.left));

        // Ctrl and the wheel are gez's, they don't scroll the picker
        const scroll_delta = if (input.ctrl(presses)) rl.Vector2.zero() else rl.getMouseWheelMoveV().multiply(.{ .x = 6, .y = 6 });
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

        // a dropped ROM takes the place of the running one, picker open or not
        if (rl.isFileDropped()) {
            const dropped = rl.loadDroppedFiles();
            defer rl.unloadDroppedFiles(dropped);
            if (dropped.count > 0) interface.drop(rl.getTime(), std.mem.span(dropped.paths[0]));
        }

        if (!paused) {
            // the keyboard's the UI's while the picker's open
            gameboy.setButtons(if (interface.capturesKeys()) .empty else input.held(presses, interface.bindings));
            gameboy.tick(delta_sec);

            logSerial(&gameboy);

            if (sound) audio.queue(gameboy.audioFrames());
            gameboy.clearAudio();
        }

        // a font or size being picked shows straight away
        font.use(allocator, io, resources, interface.font());

        const output = interface.layout(.{
            .width = @floatFromInt(rl.getScreenWidth()),
            .height = @floatFromInt(rl.getScreenHeight()),
            .now = rl.getTime(),
            .picture = &gameboy.ppu,
            .screen_width = gb.getScreenWidth(),
            .screen_height = gb.getScreenHeight(),
            .cart_title = if (gameboy.insertedCart()) |cart| cart.title() else null,
            .powered = gameboy.isPoweredOn(),
            .paused = paused,
            // TODO: raylib (GLFW) only says when a file's dropped, not while it's dragged over
            .dropping = false,
            .pointer = .{
                .x = mouse_pos.x,
                .y = mouse_pos.y,
                .down = rl.isMouseButtonDown(.left),
                .pressed = rl.isMouseButtonPressed(.left),
                .released = rl.isMouseButtonReleased(.left),
            },
            .keys = pressedKeys(presses),
            .key_pressed = presses.first(),
            .shortcut_key = presses.firstExceptCtrl(),
            .key_name = input.keyName,
            .measure_text = Renderer.measureText,
        });

        const wanted_cursor: rl.MouseCursor = if (output.pointing) .pointing_hand else .default;
        if (wanted_cursor != cursor) {
            rl.setMouseCursor(wanted_cursor);
            cursor = wanted_cursor;
        }

        // a volume that's being picked plays straight away.
        const wanted_volume = interface.volume();
        if (sound and wanted_volume != volume) {
            audio.setVolume(wanted_volume);
            volume = wanted_volume;
        }

        // use the palette as selected in the settings
        renderer.setPalette(interface.shades());

        // draw
        rl.beginDrawing();
        renderer.draw(output.commands);
        // rl.drawFPS(0, 0);
        rl.endDrawing();

        // what the UI asked for happens once the frame's drawn, as its render commands point into
        // the cart's title and the picker's listing that these can free
        if (output.action) |action| switch (action) {
            .quit => break,
            .open_picker => interface.openPicker(allocator, io, start_directory) catch |err| {
                interface.notify(rl.getTime(), "Can't open the picker, {t}", .{err});
            },
            .load => |path| if (openRom(allocator, io, slot, path)) {
                paused = false;
            },
        };
    }
}

/// The keys pressed since the last frame, for the UI.
/// They come from raylib's queue of presses, as a key can come back up in the same frame
/// (keyboards with tap-hold keys send both at once), and `isKeyPressed` misses those.
/// The arrows repeat while they're held.
fn pressedKeys(presses: input.Presses) ui.Keys {
    return .{
        .up = presses.has(.up) or rl.isKeyPressedRepeat(.up),
        .down = presses.has(.down) or rl.isKeyPressedRepeat(.down),
        .left = presses.has(.left) or rl.isKeyPressedRepeat(.left),
        .right = presses.has(.right) or rl.isKeyPressedRepeat(.right),
        .enter = presses.has(.enter) or presses.has(.kp_enter),
        .escape = presses.has(.escape),
    };
}

/// The printable ASCII, the × in the scale, and the … that cuts a long path short
const font_codepoints = blk: {
    var codepoints: [97]i32 = undefined;
    for (codepoints[0..95], ' '..) |*codepoint, char| codepoint.* = char;
    codepoints[95] = '×';
    codepoints[96] = '…';
    break :blk codepoints;
};

const builtin_font = @embedFile("resources/RobotoMono-Regular.ttf");

/// The font the text styles are loaded in, and the size
const LoadedFont = struct {
    font: ?ui.Ui.Font = null,
    /// the font file's bytes, to load it at another size without reading it again
    data: ?[]u8 = null,

    /// Loads a font for each text style in `wanted`'s file at its size, unless they're loaded.
    /// One that can't be loaded gets the built-in one, and a notice saying why.
    fn use(self: *LoadedFont, allocator: std.mem.Allocator, io: std.Io, resources: Resources, wanted: ui.Ui.Font) void {
        if (self.font) |loaded| if (loaded.eql(wanted)) return;
        const same_file = if (self.font) |loaded| (ui.Ui.Font{ .file = loaded.file, .size = wanted.size }).eql(wanted) else false;
        if (!same_file) {
            if (self.data) |data| allocator.free(data);
            self.data = null;
            if (wanted.file) |file| self.data = resources.readFont(allocator, io, file) catch |err| data: {
                std.log.err("can't read the font {s}: {t}", .{ file, err });
                interface.notify(rl.getTime(), "Can't read the font {s}, {t}", .{ file, err });
                break :data null;
            };
        }
        self.font = wanted;

        const extension = if (wanted.file) |file| std.fs.path.extension(file) else ".ttf";
        for (std.enums.values(ui.Text)) |text| {
            const size = text.size(wanted.size);
            if (self.data) |data| if (loadFont(data, extension, @backingInt(text), size)) continue else |err| {
                std.log.err("can't load the font {s}: {t}", .{ wanted.file.?, err });
                interface.notify(rl.getTime(), "Can't load the font {s}, using Roboto Mono for now", .{std.fs.path.stem(wanted.file.?)});
            };
            loadFont(builtin_font, ".ttf", @backingInt(text), size) catch |err| std.log.err("can't load the built-in font: {t}", .{err});
        }
        // the sizes clay measured are for the fonts before
        cl.resetMeasureTextCache();
    }
};

/// Loaded at the size it's drawn at, so text is drawn pixel for pixel. It takes the place of the
/// font with the id.
fn loadFont(file_data: []const u8, extension: []const u8, font_id: u16, font_size: u16) !void {
    var file_type: [8:0]u8 = @splat(0);
    if (extension.len >= file_type.len) return error.UnknownFontType;
    @memcpy(file_type[0..extension.len], extension);
    const font = try rl.loadFontFromMemory(file_type[0..extension.len :0], file_data, font_size, &font_codepoints);
    rl.setTextureFilter(font.texture, .bilinear);
    if (Renderer.fonts[font_id]) |old| rl.unloadFont(old);
    Renderer.fonts[font_id] = font;
}

fn loadScreenTexture(width: comptime_int, height: comptime_int) !void {
    const image: rl.Image = rl.genImageColor(width, height, rl.Color.blank);
    renderer.screen_texture = try rl.loadTextureFromImage(image);
    rl.unloadImage(image);
}

const clay_log = std.log.scoped(.clay);

/// clay's complaints about the layout, like two elements with the same id
fn logClayError(data: cl.ErrorData) callconv(.c) void {
    clay_log.err("{t}: {s}", .{ data.error_type, data.error_text.chars[0..@intCast(data.error_text.length)] });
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
