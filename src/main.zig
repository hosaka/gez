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
const Appearance = @import("./desktop/appearance.zig").Appearance;
const dirs = @import("./desktop/dirs.zig");
const Resources = @import("./resources.zig");
const Config = @import("./config.zig");
const State = @import("./state.zig");
const InputMap = @import("./input/bindings.zig").InputMap;

var gameboy: gb.Gameboy = undefined;
var renderer: Renderer = undefined;
var interface: ui.Ui = .{
    .bindings = input.defaults.bindings,
    .pad_bindings = input.defaults.pad_bindings,
    .shortcuts = input.defaults.shortcuts,
    .defaults = input.defaults,
};

const log = std.log.scoped(.gez);
var log_level: std.log.Level = .warn;

pub const std_options: std.Options = .{
    .log_level = .debug,
    .logFn = logUpTo,
};

/// Prints what's at `log_level` or higher, for every scope
fn logUpTo(comptime level: std.log.Level, comptime scope: @EnumLiteral(), comptime format: []const u8, args: anytype) void {
    if (@backingInt(level) > @backingInt(log_level)) return;
    std.log.defaultLog(level, scope, format, args);
}

test {
    // zig only runs tests in files that are referenced from a test, see gameboy.zig
    _ = gb;
    _ = cli;
    _ = ui;
    _ = input;
    _ = Resources;
    _ = @import("./png.zig");
    _ = @import("./render/nanosvg.zig");
    _ = @import("./testrom.zig");
    _ = @import("./desktop/appearance.zig");
    _ = @import("./desktop/dbus.zig");
    _ = dirs;
    _ = Config;
    _ = State;
    _ = @import("./zog.zig");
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

    // until the config says otherwise
    log_level = parsed.log_level orelse .warn;

    var stdout_buffer: [1024]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(io, &stdout_buffer);
    switch (parsed.action) {
        .load => |options| return load(allocator, io, init.environ_map, parsed, options),
        .version => try stdout.interface.print("gez {s}\n", .{build_options.version}),
        .help => |command| try cli.printHelp(&stdout.interface, command),
    }
    try stdout.interface.flush();
    return 0;
}

/// Opens the window, with the ROM's cart in the slot and the console switched on. Without a ROM
/// the slot's empty and the console's switched off.
fn load(allocator: std.mem.Allocator, io: std.Io, environ: *const std.process.Environ.Map, args: cli.Args, options: cli.Load) !u8 {
    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var files = Files.open(allocator, arena, io, environ, args.config) catch |err| switch (err) {
        error.NoConfig => {
            log.err("there's no config at {s}", .{args.config.?});
            return 1;
        },
        // it's said what's wrong with it
        error.BadConfig => return 1,
        else => |e| return e,
    };
    defer files.deinit();
    const config = files.config;
    log_level = args.log_level orelse config.log_level;
    const backend = args.renderer orelse config.renderer;
    if (!config.input.worksWith(backend)) {
        log.err("the {t} input can't read what's pressed in the {t} renderer's window", .{ config.input, backend });
        return 1;
    }

    const bootrom_path = options.bootrom orelse if (files.config_path) |path| try config.bootromPath(arena, path) else null;
    const bootrom = if (bootrom_path) |path| gb.bootrom.read(io, path) catch |err| {
        log.err("can't load the bootrom {s}: {s}", .{ path, whyNot(err) });
        return 1;
    } else gb.bootrom.default;

    // the cart outlives the console it's in
    var slot: Slot = .{ .options = .{
        .bootrom = bootrom,
        .skip_bootrom = options.skip_bootrom or config.skip_bootrom,
        .fixed = args.fixed,
    } };
    defer slot.deinit(allocator, io);
    try gameboy.init(allocator);
    defer gameboy.deinit();
    if (options.rom) |path| {
        slot.load(allocator, io, path) catch |err| {
            log.err("can't load {s}: {s}", .{ path, whyNot(err) });
            return 1;
        };
        files.remember(io, path, null);
    }

    // it carries on without sound if there's no device to play it on
    const sound = switch (config.audio) {
        .miniaudio => if (audio.init(allocator)) true else |err| no_sound: {
            log.warn("no sound: {t}", .{err});
            break :no_sound false;
        },
    };
    defer if (sound) audio.deinit();

    // for the System theme, light or dark as the desktop is
    var appearance: Appearance = .open(io, environ);
    defer appearance.close();

    interface.settings = config.settings.toUi();
    // unmuting goes back to the default if it was saved muted
    if (interface.settings.volume != 0) interface.unmuted_volume = interface.settings.volume;
    const map = config.inputMap();
    interface.bindings = map.bindings;
    interface.pad_bindings = map.pad_bindings;
    interface.shortcuts = map.shortcuts;

    switch (backend) {
        .raylib => switch (config.input) {
            .raylib => try runRaylib(allocator, io, sound, &slot, &appearance, &files),
        },
    }
    return 0;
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

    /// The paths go in `arena`, and so do the config's strings. A config that's `given` has to be
    /// there and be right, gez's own is left out when it isn't.
    fn open(gpa: std.mem.Allocator, arena: std.mem.Allocator, io: std.Io, environ: *const std.process.Environ.Map, given: ?[]const u8) !Files {
        const config_path = given orelse try dirs.file(arena, environ, .config, "config.zon");
        const state_path = try dirs.file(arena, environ, .state, "state.zon");
        if (config_path == null) log.warn("there's no home directory for the config and state, gez goes with its defaults", .{});

        var config: Config = .{};
        var config_unreadable = false;
        if (config_path) |path| read: {
            const read = Config.read(gpa, arena, io, path) catch |err| switch (err) {
                error.OutOfMemory => |e| return e,
                error.Unreadable => {
                    if (given != null) return error.BadConfig;
                    config_unreadable = true;
                    break :read;
                },
            };
            config = read orelse {
                if (given != null) return error.NoConfig;
                log.info("there's no config at {s}, gez goes with its defaults", .{path});
                break :read;
            };
        }

        return .{
            .gpa = gpa,
            .config_path = config_path,
            .config = config,
            .config_unreadable = config_unreadable,
            .state_path = state_path,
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

test "a config on the command line is read in place of gez's own, and has to be there" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    // no home, so neither of gez's own
    var environ: std.process.Environ.Map = .init(allocator);
    defer environ.deinit();
    const dir = try std.fs.path.join(arena.allocator(), &.{ ".zig-cache", "tmp", &tmp.sub_path });

    const missing = try std.fs.path.join(arena.allocator(), &.{ dir, "missing.zon" });
    try std.testing.expectError(error.NoConfig, Files.open(allocator, arena.allocator(), io, &environ, missing));

    try tmp.dir.writeFile(io, .{ .sub_path = "mine.zon", .data = ".{ .log_level = .debug }" });
    const mine = try std.fs.path.join(arena.allocator(), &.{ dir, "mine.zon" });
    var files = try Files.open(allocator, arena.allocator(), io, &environ, mine);
    defer files.deinit();
    try std.testing.expectEqualStrings(mine, files.config_path.?);
    try std.testing.expectEqual(.debug, files.config.log_level);
}

/// The cart in the console's slot. Loading a ROM swaps it for a new one. What a cart's battery
/// keeps is saved next to its ROM, read when it goes in and kept up to date with the cart while
/// it's played, like the battery would, and written once more when it comes out or gez quits.
/// The console's state can be saved next to it too, and loaded back to carry on from there.
const Slot = struct {
    cart: ?gb.Cart = null,
    /// where the cart's saved, null for one without a battery
    save_path: ?[]u8 = null,
    /// where the console's state is saved, null while the slot's empty
    state_path: ?[]u8 = null,
    /// what the console's switched on with
    options: gb.Gameboy.Options,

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
        gameboy.powerOff();
        try gameboy.powerOn(self.options);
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

        gameboy.powerOff();
        _ = gameboy.ejectCart() catch unreachable; // it's switched off
        self.empty(allocator);
        self.cart = cart;
        self.save_path = save_path;
        self.state_path = state_path;
        gameboy.insertCart(&self.cart.?) catch unreachable; // switched off, and the slot's empty
        try gameboy.powerOn(self.options);
    }

    /// Saves the console's state in place of the one that was there
    fn saveState(self: *Slot, allocator: std.mem.Allocator, io: std.Io) !void {
        const path = self.state_path orelse return error.NoGame;
        try replaceFile(io, path, gb.Gameboy.saveState, .{ &gameboy, allocator });
        log.debug("saved the state to {s}", .{path});
    }

    /// Puts the console back the way it was when its state was saved
    fn loadState(self: *Slot, allocator: std.mem.Allocator, io: std.Io) !void {
        const path = self.state_path orelse return error.NoGame;
        const state = try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .unlimited);
        defer allocator.free(state);
        try gameboy.loadState(allocator, state, unixTime(io));
        log.debug("loaded the state from {s}", .{path});
    }
};

/// A cart with the ROM at `path`, and with what its battery kept put back from its save, if it has
/// one. Where the save is comes with it.
fn openCart(allocator: std.mem.Allocator, io: std.Io, path: []const u8) !struct { gb.Cart, ?[]u8 } {
    const rom = try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .unlimited);
    defer allocator.free(rom);
    log.debug("loaded {} bytes from {s}", .{ rom.len, path });
    // the cart keeps its own copy of the ROM
    var cart = try gb.Cart.init(allocator, rom);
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
fn writeSave(io: std.Io, cart: *gb.Cart, path: []const u8) !void {
    try replaceFile(io, path, gb.Cart.save, .{cart});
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
    rom[0x0147] = @backingInt(gb.Cart.CartType.mbc1_ram_battery);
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
        var slot: Slot = .{ .cart = slot_cart, .save_path = slot_path, .options = .{} };
        defer slot.deinit(allocator, io);
        const in_slot = &slot.cart.?;
        in_slot.write(0x0000, 0x0A); // RAM on
        in_slot.write(0xA000, 0x42);
        try slot.autosave(io);
        try std.testing.expectError(error.FileNotFound, tmp.dir.access(io, "game.sav", .{}));

        for (0..gb.Cart.QuietCycles) |_| in_slot.tick();
        try slot.autosave(io);
        const saved = try tmp.dir.readFileAlloc(io, "game.sav", allocator, .unlimited);
        defer allocator.free(saved);
        try std.testing.expectEqual(0x42, saved[0]);
    }

    // a cart without a battery has no save
    rom[0x0147] = @backingInt(gb.Cart.CartType.mbc1_ram);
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

    try gameboy.init(allocator);
    defer gameboy.deinit();
    var slot: Slot = .{ .options = .{ .skip_bootrom = true } };
    defer slot.deinit(allocator, io);
    try std.testing.expectError(error.NoGame, slot.saveState(allocator, io));

    try slot.load(allocator, io, rom_path);
    try std.testing.expectError(error.FileNotFound, slot.loadState(allocator, io));
    gameboy.tickOneFrame();
    try slot.saveState(allocator, io);
    try tmp.dir.access(io, "game.state", .{});
    const pc = gameboy.cpu.reg.pc;

    gameboy.tickOneFrame();
    try std.testing.expect(gameboy.cpu.reg.pc != pc);
    try slot.loadState(allocator, io);
    try std.testing.expectEqual(pc, gameboy.cpu.reg.pc);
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

/// Loads the ROM in place of the running one, and says why not when it can't
fn openRom(allocator: std.mem.Allocator, io: std.Io, slot: *Slot, path: []const u8) bool {
    slot.load(allocator, io, path) catch |err| {
        log.err("can't load {s}: {s}", .{ path, whyNot(err) });
        interface.notify(rl.getTime(), "Can't load {s}, {s}", .{ std.fs.path.basename(path), whyNot(err) });
        return false;
    };
    return true;
}

/// Saves the console's state, and says so, or why not
fn saveState(allocator: std.mem.Allocator, io: std.Io, slot: *Slot) void {
    if (slot.saveState(allocator, io)) {
        interface.notify(rl.getTime(), "State saved", .{});
    } else |err| {
        log.err("can't save the state: {s}", .{whyNot(err)});
        interface.notify(rl.getTime(), "Can't save the state, {s}", .{whyNot(err)});
    }
}

/// Loads the console's state, and says so, or why not
fn loadState(allocator: std.mem.Allocator, io: std.Io, slot: *Slot) void {
    if (slot.loadState(allocator, io)) {
        interface.notify(rl.getTime(), "State loaded", .{});
    } else |err| switch (err) {
        error.FileNotFound => interface.notify(rl.getTime(), "There's no state saved yet", .{}),
        else => {
            log.err("can't load the state: {s}", .{whyNot(err)});
            interface.notify(rl.getTime(), "Can't load the state, {s}", .{whyNot(err)});
        },
    }
}

/// Fast forward runs this many of the Game Boy's frames, at most
const fast_forward_speed = 8;
/// seconds of the window's frame that fast forward can take, the rest is for drawing it
const fast_forward_budget = 0.012;

fn fastForward(console: *gb.Gameboy) void {
    const start = rl.getTime();
    for (0..fast_forward_speed) |_| {
        if (rl.getTime() - start >= fast_forward_budget) break;
        console.tickOneFrame();
    }
}

/// A window drawn by raylib, with clay's layout
fn runRaylib(allocator: std.mem.Allocator, io: std.Io, sound: bool, slot: *Slot, appearance: *Appearance, files: *Files) !void {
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
    Renderer.routeLogging(log_level);
    rl.setConfigFlags(.{ .msaa_4x_hint = true, .window_resizable = true });
    rl.initWindow(windowWidth, windowHeight, "gez");
    defer rl.closeWindow();
    renderer = .init(allocator);
    defer renderer.deinit();
    rl.setTargetFPS(60);
    rl.setExitKey(.null);
    if (files.config_unreadable) interface.notify(rl.getTime(), "config.zon has a mistake in it, gez goes with its defaults", .{});

    try loadScreenTexture(gb.getScreenWidth(), gb.getScreenHeight());

    // the ROM picker starts out next to gez itself, and its resources are there too
    const start_directory = std.process.executableDirPathAlloc(io, allocator) catch try allocator.dupe(u8, ".");
    defer allocator.free(start_directory);
    defer interface.deinit(allocator);
    // or where it was last time, if that's still there
    if (files.state.picker_directory) |directory| if (std.Io.Dir.cwd().access(io, directory, .{})) {
        interface.picker_directory = try allocator.dupe(u8, directory);
    } else |err| log.debug("the picker was in {s}, but it can't be opened: {t}", .{ directory, err });
    // before the UI lets go of it
    defer files.rememberPicker(io, interface.pickerDirectory());
    var resources: Resources = try .find(allocator, start_directory);
    defer resources.deinit(allocator);
    const fonts = resources.fonts(allocator, io) catch |err| fonts: {
        log.warn("can't list the fonts in {s}: {t}", .{ resources.dir, err });
        break :fonts &.{};
    };
    defer Resources.freeFonts(allocator, fonts);
    interface.fonts = fonts;

    var font: LoadedFont = .{};
    defer if (font.data) |data| allocator.free(data);
    font.use(allocator, io, resources, interface.font());

    var volume: ?f32 = null;
    var cursor: rl.MouseCursor = .default;

    var paused = false;
    var fast_forward = false;
    // the gamepads' names, for the UI each frame
    var pad_names: [input.max_pads][]const u8 = undefined;

    while (!rl.windowShouldClose()) {
        // taken once a frame, for both the Game Boy and the UI
        const presses: input.Presses = .take();

        // gez's own keys, but not while a control's waiting to take whatever key comes next
        if (!interface.waitingForKey()) if (input.command(presses, interface.shortcuts)) |command| switch (command) {
            .open_rom => openPicker(allocator, io, start_directory),
            .pause => paused = !paused,
            .fast_forward => fast_forward = !fast_forward,
            .mute => interface.toggleMute(),
            .reset => {
                reset(slot);
                paused = false;
            },
            .save_state => saveState(allocator, io, slot),
            .load_state => loadState(allocator, io, slot),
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
            gameboy.setButtons(if (interface.capturesKeys()) .empty else input.held(presses, interface.bindings, interface.pad_bindings));
            if (fast_forward) fastForward(&gameboy) else gameboy.tick(delta_sec);
            slot.autosave(io) catch interface.notify(rl.getTime(), "Can't save {s}", .{std.fs.path.basename(slot.save_path.?)});

            logSerial(&gameboy);

            // it's too fast to play, it's quiet until it's back to normal speed
            if (sound and !fast_forward) audio.queue(gameboy.audioFrames());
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
            .cart = gameboy.insertedCart(),
            .powered = gameboy.isPoweredOn(),
            .paused = paused,
            .fast_forward = fast_forward,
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
            .pad_pressed = input.padPressed(),
            .pads = input.padNames(&pad_names),
            .pad_button_name = input.padButtonName,
            .measure_text = Renderer.measureText,
            .prefers_dark = appearance.prefersDark(),
        });

        const wanted_cursor: rl.MouseCursor = if (output.pointing) .pointing_hand else .default;
        if (wanted_cursor != cursor) {
            rl.setMouseCursor(wanted_cursor);
            cursor = wanted_cursor;
        }

        // a volume that's being picked plays straight away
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
            .open_picker => openPicker(allocator, io, start_directory),
            .load => |path| if (openRom(allocator, io, slot, path)) {
                paused = false;
                files.remember(io, path, interface.pickerDirectory());
            },
            .reset => {
                reset(slot);
                paused = false;
            },
            .pause => paused = !paused,
            .fast_forward => fast_forward = !fast_forward,
            .save_config => saveConfig(io, files),
        };
    }
}

/// Writes the settings and controls to the config, and says why not when it can't
fn saveConfig(io: std.Io, files: *Files) void {
    files.saveConfig(io, interface.settings, .{
        .bindings = interface.bindings,
        .pad_bindings = interface.pad_bindings,
        .shortcuts = interface.shortcuts,
    }) catch |err| {
        const why = switch (err) {
            error.NoHome => "there's no home directory to keep it in",
            error.ConfigUnreadable => "config.zon has a mistake in it",
            else => @errorName(err),
        };
        log.err("can't save the config: {s}", .{why});
        interface.notify(rl.getTime(), "Can't save the config, {s}", .{why});
    };
}

/// Opens the ROM picker, and says why not when it can't
fn openPicker(gpa: std.mem.Allocator, io: std.Io, start_directory: []const u8) void {
    interface.openPicker(gpa, io, start_directory) catch |err| interface.notify(rl.getTime(), "Can't open the picker, {t}", .{err});
}

/// Switches the console off and on again with the same cart, and says why not when it can't
fn reset(slot: *Slot) void {
    slot.reset() catch |err| interface.notify(rl.getTime(), "Can't reset, {t}", .{err});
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
                log.err("can't read the font {s}: {t}", .{ file, err });
                interface.notify(rl.getTime(), "Can't read the font {s}, {t}", .{ file, err });
                break :data null;
            };
        }
        self.font = wanted;

        const extension = if (wanted.file) |file| std.fs.path.extension(file) else ".ttf";
        for (std.enums.values(ui.Text)) |text| {
            const size = text.size(wanted.size);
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
