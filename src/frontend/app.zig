//! gez's window, with the console in it

const std = @import("std");
const builtin = @import("builtin");
const rl = @import("raylib");
const cl = @import("zclay");
const gez = @import("gez");

const frontend = @import("frontend.zig");
const ui = @import("ui.zig");
const Renderer = @import("render/raylib.zig").Renderer;
const audio = @import("audio/miniaudio.zig");
const input = @import("input/raylib.zig");
const Resources = @import("resources.zig");
const themes = @import("themes.zig");
const Config = @import("config.zig");
const State = @import("state.zig");
const InputMap = @import("input/bindings.zig").InputMap;
const RenderBackend = @import("render.zig").Backend;

pub const App = @This();

const log = std.log.scoped(.gez);

const web = builtin.os.tag == .emscripten;

gpa: std.mem.Allocator,
io: std.Io,
/// what lasts as long as the window does
arena_state: std.heap.ArenaAllocator,
files: Files,
gameboy: gez.Gameboy,
slot: Slot,
sound: bool,
interface: ui.Ui,
renderer: Renderer,
clay_memory: []u8,
/// where the picker starts out
start_directory: []const u8,
resources: Resources,
fonts: []const []const u8,
font: LoadedFont = .{},
volume: ?f32 = null,
cursor: rl.MouseCursor = .default,
paused: bool = false,
fast_forward: bool = false,
/// the gamepads' names, for the UI each frame
pad_names: [input.max_pads][]const u8 = undefined,
serial: SerialLog = .{},
file_dialog: ?*const fn () void,
haptic: ?*const fn () void,
/// the joypad's buttons that fingers were pressing in the last frame
touched: std.EnumSet(gez.Button) = .empty,

pub const Options = struct {
    /// null when there's nowhere to keep it, gez goes with its defaults then
    config_path: ?[]const u8,
    /// one that's asked for by name has to be there and be right
    config_required: bool = false,
    state_path: ?[]const u8,
    start_directory: []const u8,
    resources_dir: []const u8,
    /// without one the slot's empty and the console's switched off
    rom: ?[]const u8 = null,
    /// in place of the config's
    bootrom: ?[]const u8 = null,
    skip_bootrom: bool = false,
    fixed: std.EnumSet(gez.Bug) = .empty,
    log_level: ?std.log.Level = null,
    renderer: ?RenderBackend = null,
    /// The platform's own file dialog, which the picker opens for a ROM out of its reach. What's
    /// picked comes back in `Host.picked`.
    file_dialog: ?*const fn () void = null,
    /// What a finger feels when it presses one of the joypad's buttons
    haptic: ?*const fn () void = null,
    /// the picker doesn't go up out of it
    picker_top: ?[]const u8 = null,
    /// a page has nothing to quit
    can_quit: bool = true,
    /// for a touch screen
    joypad: bool = false,
};

/// What the platform knows that the frame goes by
pub const Host = struct {
    /// for the System theme
    prefers_dark: bool = false,
    /// a ROM from the platform's file dialog
    picked: ?[]const u8 = null,
    /// what the UI keeps clear of
    insets: Insets = .{},
    /// the platform's Back, which closes what's open like Esc
    back: bool = false,
};

pub const Insets = ui.Insets;

const window_width = 800;
const window_height = 450;

/// Opens the window, with the ROM's cart in the slot and the console switched on. Without a ROM
/// the slot's empty and the console's switched off. It's `error.StartFailed` once it's logged why
/// it can't.
pub fn init(self: *App, gpa: std.mem.Allocator, io: std.Io, options: Options) !void {
    self.* = .{
        .gpa = gpa,
        .io = io,
        .arena_state = .init(gpa),
        .files = undefined,
        .gameboy = undefined,
        .slot = undefined,
        .sound = false,
        .interface = .{
            .bindings = input.defaults.bindings,
            .pad_bindings = input.defaults.pad_bindings,
            .shortcuts = input.defaults.shortcuts,
            .defaults = input.defaults,
        },
        .renderer = undefined,
        .clay_memory = &.{},
        .start_directory = undefined,
        .resources = undefined,
        .fonts = &.{},
        .file_dialog = options.file_dialog,
        .haptic = options.haptic,
    };
    errdefer self.arena_state.deinit();
    const arena = self.arena_state.allocator();

    self.files = Files.open(gpa, arena, io, options.config_path, options.config_required, options.state_path) catch |err| switch (err) {
        error.NoConfig => {
            log.err("there's no config at {s}", .{options.config_path.?});
            return error.StartFailed;
        },
        // it's said what's wrong with it
        error.BadConfig => return error.StartFailed,
        else => |e| return e,
    };
    errdefer self.files.deinit();
    const config = self.files.config;
    frontend.log_level = options.log_level orelse config.log_level;
    const backend = options.renderer orelse config.renderer;
    if (!config.input.worksWith(backend)) {
        log.err("the {t} input can't read what's pressed in the {t} renderer's window", .{ config.input, backend });
        return error.StartFailed;
    }

    const bootrom_path = options.bootrom orelse if (self.files.config_path) |path| try config.bootromPath(arena, path) else null;
    const bootrom = if (bootrom_path) |path| readBootrom(io, path) catch |err| {
        log.err("can't load the bootrom {s}: {s}", .{ path, whyNot(err) });
        return error.StartFailed;
    } else gez.bootrom.default;

    // the cart outlives the console it's in
    self.slot = .{ .console = &self.gameboy, .options = .{
        .bootrom = bootrom,
        .skip_bootrom = options.skip_bootrom or config.skip_bootrom,
        .fixed = options.fixed,
    } };
    errdefer self.slot.deinit(gpa, io);
    try self.gameboy.init(gpa);
    errdefer self.gameboy.deinit();
    if (options.rom) |path| {
        self.slot.load(gpa, io, path) catch |err| {
            log.err("can't load {s}: {s}", .{ path, whyNot(err) });
            return error.StartFailed;
        };
        self.files.remember(io, path, null);
    }

    // it carries on without sound if there's no device to play it on
    self.sound = switch (config.audio) {
        .miniaudio => if (audio.init(gpa)) true else |err| no_sound: {
            log.warn("no sound: {t}", .{err});
            break :no_sound false;
        },
    };
    errdefer if (self.sound) audio.deinit();

    self.interface.settings = config.settings.toUi();
    // unmuting goes back to the default if it was saved muted
    if (self.interface.settings.volume != 0) self.interface.unmuted_volume = self.interface.settings.volume;
    const map = config.inputMap();
    self.interface.bindings = map.bindings;
    self.interface.pad_bindings = map.pad_bindings;
    self.interface.shortcuts = map.shortcuts;

    self.clay_memory = try gpa.alloc(u8, cl.minMemorySize());
    errdefer forgetClay(gpa, self.clay_memory);
    _ = cl.initialize(.init(self.clay_memory), .{ .w = window_width, .h = window_height }, .{ .error_handler_function = logClayError });
    cl.setMeasureTextFunction(void, {}, Renderer.measureText);

    Renderer.routeLogging(frontend.log_level);
    rl.setConfigFlags(.{ .msaa_4x_hint = true, .window_resizable = true, .window_highdpi = builtin.os.tag == .macos });
    rl.initWindow(window_width, window_height, "Gez");
    if (!rl.isWindowReady()) return error.StartFailed;
    errdefer rl.closeWindow();
    self.renderer = try .init(gpa);
    errdefer self.renderer.deinit();
    rl.setTargetFPS(60);
    rl.setExitKey(.null);
    if (self.files.config_unreadable) self.interface.notify(rl.getTime(), "config.zon has a mistake in it, gez goes with its defaults", .{});

    self.start_directory = try arena.dupe(u8, options.start_directory);
    self.interface.platform = .{
        .can_quit = options.can_quit,
        .joypad = options.joypad,
        .picker = .{
            .top = if (options.picker_top) |top| try arena.dupe(u8, top) else null,
            .file_dialog = options.file_dialog != null,
        },
    };
    errdefer self.interface.deinit(gpa);
    // or where it was last time, if that's still there
    if (self.files.state.picker_directory) |directory| if (std.Io.Dir.cwd().access(io, directory, .{})) {
        self.interface.picker_directory = try gpa.dupe(u8, directory);
    } else |err| log.debug("the picker was in {s}, but it can't be opened: {t}", .{ directory, err });

    self.resources = .{ .dir = try arena.dupe(u8, options.resources_dir) };
    self.fonts = self.resources.fonts(gpa, io) catch |err| fonts: {
        log.warn("can't list the fonts in {s}: {t}", .{ self.resources.dir, err });
        break :fonts &.{};
    };
    self.interface.fonts = self.fonts;
    self.font.use(gpa, io, self.resources, &self.interface, Renderer.pixelRatio());

    if (self.files.config_path) |path| {
        const dir = try std.fs.path.join(arena, &.{ std.fs.path.dirname(path) orelse ".", "themes" });
        self.interface.themes = themes.read(gpa, arena, io, dir, log) catch |err| listed: {
            log.warn("can't list the themes in {s}: {t}", .{ dir, err });
            break :listed .{};
        };
    }
    // its name is kept, so saving the settings doesn't lose it while it's away
    if (self.interface.settings.theme) |name| if (self.interface.themes.find(name) == null) {
        log.warn("there's no theme {s} to load, gez goes with the default", .{name});
        self.interface.notify(rl.getTime(), "Can't load the theme {s}, using Default", .{name});
    };
}

/// Closes the window, saving the cart in the slot as it goes
pub fn deinit(self: *App) void {
    const gpa = self.gpa;
    const io = self.io;
    // before the UI lets go of it
    self.files.rememberPicker(io, self.interface.pickerDirectory());
    if (self.font.data) |data| gpa.free(data);
    Resources.freeFonts(gpa, self.fonts);
    self.interface.deinit(gpa);
    self.renderer.deinit();
    rl.closeWindow();
    forgetClay(gpa, self.clay_memory);
    if (self.sound) audio.deinit();
    self.gameboy.deinit();
    self.slot.deinit(gpa, io);
    self.files.deinit();
    self.arena_state.deinit();
}

/// What the platform's Back would close, if there's anything
pub fn closable(self: *const App) bool {
    return self.interface.closable();
}

/// gez can't be seen, and the platform can end it without warning. What the cart's battery keeps
/// is saved, and there's no sound until it's in the foreground again.
pub fn toBackground(self: *App) void {
    self.files.rememberPicker(self.io, self.interface.pickerDirectory());
    self.slot.save(self.io) catch self.interface.notify(rl.getTime(), "Can't save {s}", .{std.fs.path.basename(self.slot.save_path.?)});
    if (self.sound) audio.pause();
}

pub fn toForeground(self: *App) void {
    if (self.sound) audio.unpause();
}

/// clay's current context is in the memory, where the next App mustn't find it
fn forgetClay(gpa: std.mem.Allocator, memory: []u8) void {
    cl.setCurrentContext(null);
    gpa.free(memory);
}

/// Whether gez takes the key, raylib's code for it, when it's pressed with Ctrl. A platform with
/// shortcuts of its own leaves it to gez then, and has the rest itself.
pub fn takesShortcut(self: *const App, key: u16) bool {
    return self.interface.takesShortcut(key);
}

/// Fast forward runs this many of the Game Boy's frames, at most
const fast_forward_speed = 8;
/// seconds of the window's frame that fast forward can take, the rest is for drawing it
const fast_forward_budget = 0.012;

/// The console runs for as long as the last frame took, and the window's drawn. False once it's
/// time to quit.
pub fn frame(self: *App, host: Host) bool {
    // a page doesn't close itself, and raylib's check in the browser waits for the next frame,
    // which only works with emscripten's Asyncify
    if (!web and rl.windowShouldClose()) return false;
    const gpa = self.gpa;
    const io = self.io;

    // taken once a frame, for both the Game Boy and the UI
    const presses: input.Presses = .take();

    // gez's own keys, but not while a control's waiting to take whatever key comes next
    if (!self.interface.waitingForKey()) if (input.command(presses, self.interface.shortcuts)) |command| if (self.interface.platform.commands().contains(command)) switch (command) {
        .open_rom => self.openPicker(),
        .pause => self.paused = !self.paused,
        .fast_forward => self.fast_forward = !self.fast_forward,
        .mute => self.interface.toggleMute(),
        .reset => self.reset(),
        .save_state => self.saveState(),
        .load_state => self.loadState(),
        .quit => return false,
        .scale_up => self.interface.rescale(.up),
        .scale_down => self.interface.rescale(.down),
        .debug => cl.setDebugModeEnabled(!cl.isDebugModeEnabled()),
    };

    const mouse_pos = rl.getMousePosition();
    cl.setPointerState(.{ .x = mouse_pos.x, .y = mouse_pos.y }, rl.isMouseButtonDown(.left));

    // Ctrl and the wheel are gez's, they don't scroll the picker. In the browser and on Android what
    // scrolls can be dragged as well, raylib gives a finger as the mouse.
    const scroll_delta = if (input.ctrl(presses)) rl.Vector2.zero() else rl.getMouseWheelMoveV().multiply(.{ .x = 6, .y = 6 });
    cl.updateScrollContainers(web or builtin.abi.isAndroid(), .{ .x = scroll_delta.x, .y = scroll_delta.y }, rl.getFrameTime());

    const width: f32 = @floatFromInt(rl.getScreenWidth());
    const height: f32 = @floatFromInt(rl.getScreenHeight());
    cl.setLayoutDimensions(.{ .w = width, .h = height });

    if (self.sound) self.gameboy.setSampleRate(audio.sampleRate());

    if (host.picked) |path| self.interface.drop(rl.getTime(), path);
    // a dropped ROM takes the place of the running one, picker open or not
    if (rl.isFileDropped()) {
        const dropped = rl.loadDroppedFiles();
        defer rl.unloadDroppedFiles(dropped);
        if (dropped.count > 0) self.interface.drop(rl.getTime(), std.mem.span(dropped.paths[0]));
    }

    var finger_buffer: [10][2]f32 = undefined;
    const touched = self.interface.touched(fingers(&finger_buffer));
    // the keyboard's the UI's while the picker's open
    const held: std.EnumSet(gez.Button) = if (self.interface.capturesKeys()) .empty else input.held(presses, self.interface.bindings, self.interface.pad_bindings)
        .unionWith(touched);
    self.feelPresses(held.intersectWith(touched));

    if (!self.paused) {
        self.gameboy.setButtons(held);
        if (self.fast_forward) self.fastForward() else self.gameboy.tick(rl.getFrameTime());
        self.slot.autosave(io) catch self.interface.notify(rl.getTime(), "Can't save {s}", .{std.fs.path.basename(self.slot.save_path.?)});

        self.serial.take(&self.gameboy);

        // it's too fast to play, it's quiet until it's back to normal speed
        if (self.sound and !self.fast_forward) audio.queue(self.gameboy.audioFrames());
        self.gameboy.clearAudio();
    }

    // a font or size being picked shows straight away
    self.font.use(gpa, io, self.resources, &self.interface, Renderer.pixelRatio());

    var keys = pressedKeys(presses);
    keys.escape = keys.escape or host.back;
    const output = self.interface.layout(.{
        .width = width,
        .height = height,
        .insets = host.insets,
        .now = rl.getTime(),
        .picture = &self.renderer.screen_texture,
        .screen_width = gez.screen_width,
        .screen_height = gez.screen_height,
        .cart = self.gameboy.insertedCart(),
        .powered = self.gameboy.isPoweredOn(),
        .paused = self.paused,
        .fast_forward = self.fast_forward,
        // TODO: raylib (GLFW) only says when a file's dropped, not while it's dragged over
        .dropping = false,
        .pointer = .{
            .x = mouse_pos.x,
            .y = mouse_pos.y,
            .down = rl.isMouseButtonDown(.left),
            .pressed = rl.isMouseButtonPressed(.left),
            .released = rl.isMouseButtonReleased(.left),
        },
        .keys = keys,
        .key_pressed = presses.first(),
        .shortcut_key = presses.firstExceptCtrl(),
        .key_name = input.keyName,
        .pad_pressed = input.padPressed(),
        .pads = input.padNames(&self.pad_names),
        .pad_button_name = input.padButtonName,
        .measure_text = Renderer.measureText,
        .prefers_dark = host.prefers_dark,
        .pixel_ratio = Renderer.pixelRatio(),
        .held = held,
    });

    const wanted_cursor: rl.MouseCursor = if (output.pointing) .pointing_hand else .default;
    if (wanted_cursor != self.cursor) {
        rl.setMouseCursor(wanted_cursor);
        self.cursor = wanted_cursor;
    }

    // a volume that's being picked plays straight away
    const wanted_volume = self.interface.volume();
    if (self.sound and wanted_volume != self.volume) {
        audio.setVolume(wanted_volume);
        self.volume = wanted_volume;
    }

    self.renderer.setPalette(self.interface.shades());
    if (self.gameboy.screen()) |screen| self.renderer.setScreen(screen);

    rl.beginDrawing();
    self.renderer.draw(output.commands);
    rl.endDrawing();

    // what the UI asked for happens once the frame's drawn, as its render commands point into
    // the cart's title and the picker's listing that these can free
    if (output.action) |action| switch (action) {
        .quit => if (self.interface.platform.can_quit) return false,
        .open_picker => self.openPicker(),
        .open_file_dialog => if (self.file_dialog) |open| open(),
        .load => |path| if (self.openRom(path)) {
            self.paused = false;
            self.files.remember(io, path, self.interface.pickerDirectory());
        },
        .reset => self.reset(),
        .pause => self.paused = !self.paused,
        .fast_forward => self.fast_forward = !self.fast_forward,
        .save_config => self.saveConfig(),
    };
    return true;
}

fn fastForward(self: *App) void {
    const start = rl.getTime();
    for (0..fast_forward_speed) |_| {
        if (rl.getTime() - start >= fast_forward_budget) break;
        self.gameboy.tickOneFrame();
    }
}

/// Loads the ROM in place of the running one, and says why not when it can't
fn openRom(self: *App, path: []const u8) bool {
    self.slot.load(self.gpa, self.io, path) catch |err| {
        log.err("can't load {s}: {s}", .{ path, whyNot(err) });
        self.interface.notify(rl.getTime(), "Can't load {s}, {s}", .{ std.fs.path.basename(path), whyNot(err) });
        return false;
    };
    return true;
}

/// Saves the console's state, and says so, or why not
fn saveState(self: *App) void {
    if (self.slot.saveState(self.gpa, self.io)) {
        self.interface.notify(rl.getTime(), "State saved", .{});
    } else |err| {
        log.err("can't save the state: {s}", .{whyNot(err)});
        self.interface.notify(rl.getTime(), "Can't save the state, {s}", .{whyNot(err)});
    }
}

/// Loads the console's state, and says so, or why not
fn loadState(self: *App) void {
    if (self.slot.loadState(self.gpa, self.io)) {
        self.interface.notify(rl.getTime(), "State loaded", .{});
    } else |err| switch (err) {
        error.FileNotFound => self.interface.notify(rl.getTime(), "There's no state saved yet", .{}),
        else => {
            log.err("can't load the state: {s}", .{whyNot(err)});
            self.interface.notify(rl.getTime(), "Can't load the state, {s}", .{whyNot(err)});
        },
    }
}

/// Writes the settings and controls to the config, and says why not when it can't
fn saveConfig(self: *App) void {
    self.files.saveConfig(self.io, self.interface.settings, .{
        .bindings = self.interface.bindings,
        .pad_bindings = self.interface.pad_bindings,
        .shortcuts = self.interface.shortcuts,
    }) catch |err| {
        const why = switch (err) {
            error.NoHome => "there's no home directory to keep it in",
            error.ConfigUnreadable => "config.zon has a mistake in it",
            else => @errorName(err),
        };
        log.err("can't save the config: {s}", .{why});
        self.interface.notify(rl.getTime(), "Can't save the config, {s}", .{why});
    };
}

/// Opens the ROM picker, and says why not when it can't
fn openPicker(self: *App) void {
    self.interface.openPicker(self.gpa, self.io, self.start_directory) catch |err| self.interface.notify(rl.getTime(), "Can't open the picker, {t}", .{err});
}

/// Switches the console off and on again with the same cart, and says why not when it can't
fn reset(self: *App) void {
    self.slot.reset() catch |err| self.interface.notify(rl.getTime(), "Can't reset, {t}", .{err});
    self.paused = false;
}

/// raylib's touch points, in the layout's units
/// A finger feels a button it's come down on, or slid onto
fn feelPresses(self: *App, touched: std.EnumSet(gez.Button)) void {
    if (!touched.subsetOf(self.touched)) {
        if (self.haptic) |haptic| haptic();
    }
    self.touched = touched;
}

fn fingers(buffer: [][2]f32) []const [2]f32 {
    const count = @min(@as(usize, @intCast(rl.getTouchPointCount())), buffer.len);
    for (buffer[0..count], 0..) |*finger, i| {
        const at = rl.getTouchPosition(@intCast(i));
        finger.* = .{ at.x, at.y };
    }
    return buffer[0..count];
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

/// gez's config and state, and where they are
const Files = struct {
    gpa: std.mem.Allocator,
    config_path: ?[]const u8,
    /// what config.zon has, without the command line's options, as saving writes it back
    config: Config = .{},
    /// config.zon's there but can't be read, it isn't written over so what's in it isn't lost
    config_unreadable: bool = false,
    state_path: ?[]const u8,
    state: State,

    /// The paths go in `arena`, and so do the config's strings. A `required` config has to be
    /// there and be right, otherwise it's left out when it isn't.
    fn open(gpa: std.mem.Allocator, arena: std.mem.Allocator, io: std.Io, config_path: ?[]const u8, required: bool, state_path: ?[]const u8) !Files {
        var config: Config = .{};
        var config_unreadable = false;
        if (config_path) |path| read: {
            const read = Config.read(gpa, arena, io, path) catch |err| switch (err) {
                error.OutOfMemory => |e| return e,
                error.Unreadable => {
                    if (required) return error.BadConfig;
                    config_unreadable = true;
                    break :read;
                },
            };
            config = read orelse {
                if (required) return error.NoConfig;
                log.info("there's no config at {s}, gez goes with its defaults", .{path});
                break :read;
            };
        }

        return .{
            .gpa = gpa,
            .config_path = if (config_path) |path| try arena.dupe(u8, path) else null,
            .config = config,
            .config_unreadable = config_unreadable,
            .state_path = if (state_path) |path| try arena.dupe(u8, path) else null,
            .state = if (state_path) |path| try .read(gpa, io, path) else .init(gpa),
        };
    }

    fn deinit(self: *Files) void {
        self.state.deinit();
    }

    /// The rest of the config stays as it was
    fn saveConfig(self: *Files, io: std.Io, settings: ui.Settings, map: InputMap) !void {
        const path = self.config_path orelse return error.NoHome;
        if (self.config_unreadable) return error.ConfigUnreadable;
        self.config.settings = .fromUi(settings);
        self.config.setInputMap(map);
        try self.config.write(io, path);
    }

    /// The ROM that's gone in, and where the picker is
    fn remember(self: *Files, io: std.Io, rom: []const u8, picker_directory: ?[]const u8) void {
        // the path it was opened with might be from where gez was started
        if (std.Io.Dir.cwd().realPathFileAlloc(io, rom, self.gpa)) |absolute| {
            defer self.gpa.free(absolute);
            self.state.opened(absolute) catch |err| log.warn("can't remember {s}: {t}", .{ rom, err });
        } else |err| log.warn("can't remember {s}: {t}", .{ rom, err });
        _ = self.movePicker(picker_directory);
        self.writeState(io);
    }

    /// Writes it down only if it's moved
    fn rememberPicker(self: *Files, io: std.Io, picker_directory: ?[]const u8) void {
        if (self.movePicker(picker_directory)) self.writeState(io);
    }

    fn movePicker(self: *Files, picker_directory: ?[]const u8) bool {
        const directory = picker_directory orelse return false;
        return self.state.setPickerDirectory(directory) catch |err| {
            log.warn("can't remember {s}: {t}", .{ directory, err });
            return false;
        };
    }

    fn writeState(self: *Files, io: std.Io) void {
        const path = self.state_path orelse return;
        self.state.write(io, path) catch |err| log.warn("can't write {s}: {t}", .{ path, err });
    }
};

test "a config that's asked for by name has to be there" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    const dir = try std.fs.path.join(arena.allocator(), &.{ ".zig-cache", "tmp", &tmp.sub_path });

    const missing = try std.fs.path.join(arena.allocator(), &.{ dir, "missing.zon" });
    try std.testing.expectError(error.NoConfig, Files.open(allocator, arena.allocator(), io, missing, true, null));
    var defaults = try Files.open(allocator, arena.allocator(), io, missing, false, null);
    defer defaults.deinit();
    try std.testing.expectEqual(Config{}, defaults.config);

    try tmp.dir.writeFile(io, .{ .sub_path = "mine.zon", .data = ".{ .log_level = .debug }" });
    const mine = try std.fs.path.join(arena.allocator(), &.{ dir, "mine.zon" });
    var files = try Files.open(allocator, arena.allocator(), io, mine, true, null);
    defer files.deinit();
    try std.testing.expectEqualStrings(mine, files.config_path.?);
    try std.testing.expectEqual(.debug, files.config.log_level);
}

/// The cart in the console's slot. Loading a ROM swaps it for a new one. What a cart's battery
/// keeps is saved next to its ROM, read when it goes in and kept up to date with the cart while
/// it's played, like the battery would, and written once more when it comes out or gez quits.
/// The console's state can be saved next to it too, and loaded back to carry on from there.
const Slot = struct {
    console: *gez.Gameboy,
    cart: ?gez.Cart = null,
    /// where the cart's saved, null for one without a battery
    save_path: ?[]u8 = null,
    /// where the console's state is saved, null while the slot's empty
    state_path: ?[]u8 = null,
    /// what the console's switched on with
    options: gez.Gameboy.Options,

    /// Saves the cart before it's gone for good
    fn deinit(self: *Slot, allocator: std.mem.Allocator, io: std.Io) void {
        self.save(io) catch {}; // it's logged, and there's nothing more to be done about it now
        self.empty(allocator);
    }

    fn empty(self: *Slot, allocator: std.mem.Allocator) void {
        if (self.cart) |*cart| cart.deinit();
        if (self.save_path) |path| allocator.free(path);
        if (self.state_path) |path| allocator.free(path);
        self.cart = null;
        self.save_path = null;
        self.state_path = null;
    }

    /// Saves the cart as it comes out, if it has a battery
    fn save(self: *Slot, io: std.Io) error{SaveFailed}!void {
        try self.flush(io);
        if (self.save_path) |path| log.debug("saved {s}", .{path});
    }

    /// Keeps the save up to date with the cart's RAM while it's played, without a word, as the game
    /// writing to it doesn't mean it's saved. One that can't be written tries again once the game's
    /// written some more.
    fn autosave(self: *Slot, io: std.Io) error{SaveFailed}!void {
        const cart = if (self.cart) |*cart| cart else return;
        if (cart.needsSaving()) try self.flush(io);
    }

    /// Writes what the cart's battery keeps to its save, if it has one
    fn flush(self: *Slot, io: std.Io) error{SaveFailed}!void {
        const path = self.save_path orelse return;
        writeSave(io, &self.cart.?, path) catch |err| {
            log.err("can't save {s}: {t}", .{ path, err });
            return error.SaveFailed;
        };
    }

    /// Switches the console off and on again with the same cart in it, like the power switch.
    /// A cart with a battery keeps its RAM.
    fn reset(self: *Slot) !void {
        if (self.cart == null) return;
        self.console.powerOff();
        try self.console.powerOn(self.options);
    }

    /// Switches the console off, swaps the cart for one with the ROM at `path`, and switches it
    /// back on. The cart in the slot is saved first, and if it can't be, it stays in. A ROM that
    /// can't be loaded leaves the console as it was.
    fn load(self: *Slot, allocator: std.mem.Allocator, io: std.Io, path: []const u8) !void {
        // before the new cart's save is read, it could be the same game going back in
        try self.save(io);
        const state_path = try besideRom(allocator, path, ".state");
        const cart, const save_path = openCart(allocator, io, path) catch |err| {
            allocator.free(state_path);
            return err;
        };

        self.console.powerOff();
        _ = self.console.ejectCart() catch unreachable; // it's switched off
        self.empty(allocator);
        self.cart = cart;
        self.save_path = save_path;
        self.state_path = state_path;
        self.console.insertCart(&self.cart.?) catch unreachable; // switched off, and the slot's empty
        try self.console.powerOn(self.options);
    }

    /// Saves the console's state in place of the one that was there
    fn saveState(self: *Slot, allocator: std.mem.Allocator, io: std.Io) !void {
        const path = self.state_path orelse return error.NoGame;
        try replaceFile(io, path, gez.Gameboy.saveState, .{ self.console, allocator });
        log.debug("saved the state to {s}", .{path});
    }

    /// Puts the console back the way it was when its state was saved
    fn loadState(self: *Slot, allocator: std.mem.Allocator, io: std.Io) !void {
        const path = self.state_path orelse return error.NoGame;
        const state = try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .unlimited);
        defer allocator.free(state);
        try self.console.loadState(allocator, state, unixTime(io));
        log.debug("loaded the state from {s}", .{path});
    }
};

/// A cart with the ROM at `path`, and with what its battery kept put back from its save, if it has
/// one. Where the save is comes with it.
fn openCart(allocator: std.mem.Allocator, io: std.Io, path: []const u8) !struct { gez.Cart, ?[]u8 } {
    const rom = try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .unlimited);
    defer allocator.free(rom);
    log.debug("loaded {} bytes from {s}", .{ rom.len, path });
    // the cart keeps its own copy of the ROM
    var cart = try gez.Cart.init(allocator, rom);
    errdefer cart.deinit();
    if (!cart.battery) return .{ cart, null };

    const save_path = try besideRom(allocator, path, ".sav");
    errdefer allocator.free(save_path);
    const save = std.Io.Dir.cwd().readFileAlloc(io, save_path, allocator, .unlimited) catch |err| switch (err) {
        error.FileNotFound => {
            log.debug("no save at {s} yet", .{save_path});
            return .{ cart, save_path };
        },
        // playing without it would write over it with a fresh cart's when it came out
        else => {
            log.err("can't read {s}: {t}", .{ save_path, err });
            return error.SaveUnreadable;
        },
    };
    defer allocator.free(save);
    cart.restore(save, unixTime(io));
    log.debug("loaded {} bytes from {s}", .{ save.len, save_path });
    return .{ cart, save_path };
}

/// A ROM's files are next to it with the same name, roms/tetris.gb's save is roms/tetris.sav and
/// its state is roms/tetris.state
fn besideRom(allocator: std.mem.Allocator, rom_path: []const u8, extension: []const u8) ![]u8 {
    const name = rom_path[0 .. rom_path.len - std.fs.path.extension(rom_path).len];
    return std.mem.concat(allocator, u8, &.{ name, extension });
}

/// Writes what the cart's battery keeps to `path`
fn writeSave(io: std.Io, cart: *gez.Cart, path: []const u8) !void {
    try replaceFile(io, path, gez.Cart.save, .{cart});
}

/// Writes the file at `path` with `write`, called with `args` then the writer and the Unix time. It
/// goes to a file of its own that then takes the place of the one at `path`, so a crash halfway
/// through doesn't lose the one that was there.
fn replaceFile(io: std.Io, path: []const u8, comptime write: anytype, args: anytype) !void {
    var file = try std.Io.Dir.cwd().createFileAtomic(io, path, .{ .replace = true });
    defer file.deinit(io);
    var buffer: [4096]u8 = undefined;
    var writer = file.file.writer(io, &buffer);
    @call(.auto, write, args ++ .{ &writer.interface, unixTime(io) }) catch |err| return writer.err orelse err;
    writer.interface.flush() catch return writer.err orelse error.WriteFailed;
    try file.replace(io);
}

/// For MBC3's clock to catch up on the time between being saved and loaded
fn unixTime(io: std.Io) i64 {
    return std.Io.Clock.real.now(io).toSeconds();
}

/// The bootrom in the file at `path`
fn readBootrom(io: std.Io, path: []const u8) !gez.Bootrom {
    // one more than fits, to tell a file that's too big
    var buffer: [@sizeOf(gez.Bootrom) + 1]u8 = undefined;
    return gez.bootrom.from(try std.Io.Dir.cwd().readFile(io, path, &buffer));
}

test "a ROM's files are next to it with the same name" {
    const cases = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "roms/tetris.gb", ".sav", "roms/tetris.sav" },
        .{ "pokemon.gbc", ".sav", "pokemon.sav" },
        .{ "roms.old/homebrew", ".sav", "roms.old/homebrew.sav" },
        .{ "roms/tetris.gb", ".state", "roms/tetris.state" },
    };
    for (cases) |case| {
        const rom, const extension, const expected = case;
        const path = try besideRom(std.testing.allocator, rom, extension);
        defer std.testing.allocator.free(path);
        try std.testing.expectEqualStrings(expected, path);
    }
}

test "a cart with a battery is saved next to its ROM, and put back from there when it goes in again" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var rom: [0x8000]u8 = @splat(0);
    rom[0x0147] = @backingInt(gez.Cart.CartType.mbc1_ram_battery);
    rom[0x0149] = 0x02; // 8 KiB of RAM
    try tmp.dir.writeFile(io, .{ .sub_path = "game.gb", .data = &rom });
    const rom_path = try std.fs.path.join(allocator, &.{ ".zig-cache", "tmp", &tmp.sub_path, "game.gb" });
    defer allocator.free(rom_path);

    // it's never been saved
    var cart, const save_path = try openCart(allocator, io, rom_path);
    defer cart.deinit();
    defer allocator.free(save_path.?);
    try std.testing.expect(std.mem.endsWith(u8, save_path.?, "game.sav"));
    try std.testing.expect(std.mem.allEqual(u8, cart.ram, 0));

    cart.ram[0x1234] = 0x42;
    try writeSave(io, &cart, save_path.?);
    cart.ram[0x1234] = 0x43;
    try writeSave(io, &cart, save_path.?); // in place of the one before

    var again, const again_path = try openCart(allocator, io, rom_path);
    defer again.deinit();
    defer allocator.free(again_path.?);
    try std.testing.expectEqual(0x43, again.ram[0x1234]);

    // only the save's left beside the ROM
    var names: std.ArrayList([]const u8) = .empty;
    defer {
        for (names.items) |name| allocator.free(name);
        names.deinit(allocator);
    }
    var dir = try tmp.dir.openDir(io, ".", .{ .iterate = true });
    defer dir.close(io);
    var entries = dir.iterate();
    while (try entries.next(io)) |entry| try names.append(allocator, try allocator.dupe(u8, entry.name));
    std.mem.sort([]const u8, names.items, {}, struct {
        fn lessThan(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.lessThan);
    try std.testing.expectEqual(2, names.items.len);
    try std.testing.expectEqualStrings("game.gb", names.items[0]);
    try std.testing.expectEqualStrings("game.sav", names.items[1]);

    // once the game's done writing the slot writes it out, without waiting for gez to quit
    {
        try tmp.dir.deleteFile(io, "game.sav");
        const slot_cart, const slot_path = try openCart(allocator, io, rom_path);
        var console: gez.Gameboy = undefined;
        var slot: Slot = .{ .console = &console, .cart = slot_cart, .save_path = slot_path, .options = .{} };
        defer slot.deinit(allocator, io);
        const in_slot = &slot.cart.?;
        in_slot.write(0x0000, 0x0A); // RAM on
        in_slot.write(0xA000, 0x42);
        try slot.autosave(io);
        try std.testing.expectError(error.FileNotFound, tmp.dir.access(io, "game.sav", .{}));

        for (0..gez.Cart.QuietCycles) |_| in_slot.tick();
        try slot.autosave(io);
        const saved = try tmp.dir.readFileAlloc(io, "game.sav", allocator, .unlimited);
        defer allocator.free(saved);
        try std.testing.expectEqual(0x42, saved[0]);
    }

    // a cart without a battery has no save
    rom[0x0147] = @backingInt(gez.Cart.CartType.mbc1_ram);
    try tmp.dir.writeFile(io, .{ .sub_path = "game.gb", .data = &rom });
    var plain, const no_path = try openCart(allocator, io, rom_path);
    defer plain.deinit();
    try std.testing.expectEqual(null, no_path);
}

test "the console's state is saved next to the ROM, and loaded back from there" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const rom: [0x8000]u8 = @splat(0); // nothing but nops
    try tmp.dir.writeFile(io, .{ .sub_path = "game.gb", .data = &rom });
    const rom_path = try std.fs.path.join(allocator, &.{ ".zig-cache", "tmp", &tmp.sub_path, "game.gb" });
    defer allocator.free(rom_path);

    const console = try allocator.create(gez.Gameboy);
    defer allocator.destroy(console);
    try console.init(allocator);
    defer console.deinit();
    var slot: Slot = .{ .console = console, .options = .{ .skip_bootrom = true } };
    defer slot.deinit(allocator, io);
    try std.testing.expectError(error.NoGame, slot.saveState(allocator, io));

    try slot.load(allocator, io, rom_path);
    try std.testing.expectError(error.FileNotFound, slot.loadState(allocator, io));
    console.tickOneFrame();
    try slot.saveState(allocator, io);
    try tmp.dir.access(io, "game.state", .{});
    const pc = console.cpu.reg.pc;

    console.tickOneFrame();
    try std.testing.expect(console.cpu.reg.pc != pc);
    try slot.loadState(allocator, io);
    try std.testing.expectEqual(pc, console.cpu.reg.pc);
}

/// Why a ROM or a state couldn't be loaded, or saved, in words
fn whyNot(err: anyerror) []const u8 {
    return switch (err) {
        error.FileNotFound => "it isn't there",
        error.IsDir => "it's a folder",
        error.AccessDenied, error.PermissionDenied => "it can't be read",
        error.RomTooSmall => "it's too small to be a ROM",
        error.NotABootrom => "a DMG bootrom is 256 bytes",
        error.UnsupportedCartridge => "its cartridge type isn't supported yet",
        error.SaveUnreadable => "its save can't be read",
        error.SaveFailed => "the cart in the slot can't be saved",
        error.NoGame => "there's no game running",
        error.NotAState => "it isn't a save state",
        error.WrongGez => "it's from another version of gez",
        error.WrongRom => "it's for another ROM",
        error.CorruptState => "it's corrupt",
        else => @errorName(err),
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
    pixel_ratio: f32 = 0,
    /// the font file's bytes, to load it at another size without reading it again
    data: ?[]u8 = null,

    /// Loads a font for each text style in the font the UI wants, at its size, unless they're
    /// loaded. One that can't be loaded gets the built-in one, and the UI says why.
    fn use(self: *LoadedFont, allocator: std.mem.Allocator, io: std.Io, resources: Resources, interface: *ui.Ui, pixel_ratio: f32) void {
        const wanted = interface.font();
        if (self.font) |loaded| if (loaded.eql(wanted) and self.pixel_ratio == pixel_ratio) return;
        const same_file = if (self.font) |loaded| (ui.Ui.Font{ .file = loaded.file, .size = wanted.size }).eql(wanted) else false;
        if (!same_file) {
            if (self.data) |data| allocator.free(data);
            self.data = null;
            if (wanted.file) |file| self.data = resources.readFont(allocator, io, file) catch |err| data: {
                log.err("can't read the font {s}: {t}", .{ file, err });
                interface.notify(rl.getTime(), "Can't read the font {s}, {t}", .{ file, err });
                break :data null;
            };
        }
        self.font = wanted;
        self.pixel_ratio = pixel_ratio;

        const extension = if (wanted.file) |file| std.fs.path.extension(file) else ".ttf";
        for (std.enums.values(ui.Text)) |text| {
            const size: u16 = @intFromFloat(@round(@as(f32, @floatFromInt(text.size(wanted.size))) * pixel_ratio));
            if (self.data) |data| if (loadFont(data, extension, @backingInt(text), size)) continue else |err| {
                log.err("can't load the font {s}: {t}", .{ wanted.file.?, err });
                interface.notify(rl.getTime(), "Can't load the font {s}, using Roboto Mono for now", .{std.fs.path.stem(wanted.file.?)});
            };
            loadFont(builtin_font, ".ttf", @backingInt(text), size) catch |err| log.err("can't load the built-in font: {t}", .{err});
        }
        // the sizes clay measured are for the fonts before
        cl.resetMeasureTextCache();
    }
};

/// It takes the place of the font with the id
fn loadFont(file_data: []const u8, extension: []const u8, font_id: u16, font_size: u16) !void {
    var file_type: [8:0]u8 = @splat(0);
    if (extension.len >= file_type.len) return error.UnknownFontType;
    @memcpy(file_type[0..extension.len], extension);
    const font = try rl.loadFontFromMemory(file_type[0..extension.len :0], file_data, font_size, &font_codepoints);
    rl.setTextureFilter(font.texture, .bilinear);
    if (Renderer.fonts[font_id]) |old| rl.unloadFont(old);
    Renderer.fonts[font_id] = font;
}

const clay_log = std.log.scoped(.clay);

/// clay's complaints about the layout, like two elements with the same id
fn logClayError(data: cl.ErrorData) callconv(.c) void {
    clay_log.err("{t}: {s}", .{ data.error_type, data.error_text.chars[0..@intCast(data.error_text.length)] });
}

/// What the ROM's sent over the serial port, logged a line at a time as the bytes come in over a
/// few frames. A ROM that never sends a newline still gets logged one buffer at a time.
const SerialLog = struct {
    line: [256]u8 = undefined,
    len: usize = 0,

    const serial_log = std.log.scoped(.serial);

    fn take(self: *SerialLog, console: *gez.Gameboy) void {
        for (console.serialOutput()) |byte| {
            if (byte != '\n') {
                self.line[self.len] = byte;
                self.len += 1;
            }
            if (byte == '\n' or self.len == self.line.len) {
                serial_log.debug("{s}", .{self.line[0..self.len]});
                self.len = 0;
            }
        }
        console.clearSerial();
    }
};
