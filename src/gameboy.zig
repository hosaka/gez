const std = @import("std");

pub const Cart = @import("./cart.zig").Cart;
pub const AudioFrame = @import("./apu.zig").Frame;
pub const Bug = @import("./cpu.zig").Bug;
pub const Button = @import("./joypad.zig").Button;
pub const bootrom = @import("./bootrom.zig");
pub const Bootrom = bootrom.Bootrom;
const Cpu = @import("./cpu.zig").Cpu;
const Mmu = @import("./memory.zig").Mmu;
const Ppu = @import("./ppu.zig").Ppu;
const savestate = @import("./savestate.zig");

const MasterClock = 4_194_304; // Hz

pub fn getScreenWidth() comptime_int {
    return Ppu.ScreenWidth;
}

pub fn getScreenHeight() comptime_int {
    return Ppu.ScreenHeight;
}

pub const Gameboy = @This();

test {
    // pull in all the tests
    _ = @import("./alu.zig");
    _ = @import("./apu.zig");
    _ = bootrom;
    _ = @import("./cart.zig");
    _ = @import("./cpu.zig");
    _ = @import("./dma.zig");
    _ = @import("./instructions.zig");
    _ = @import("./joypad.zig");
    _ = @import("./mbc.zig");
    _ = @import("./memory.zig");
    _ = @import("./ppu.zig");
    _ = savestate;
    _ = @import("./timer.zig");
}

mmu: Mmu, // the APU's in here, with the timer
cpu: Cpu,
ppu: Ppu,
powered_on: bool,

pub const Options = struct {
    bootrom: Bootrom = bootrom.default,
    /// start at 0x0100 with the registers already set
    skip_bootrom: bool = false,
    /// the DMG's bugs to leave out
    fixed: std.EnumSet(Bug) = .empty,
};

/// A console switched off, with nothing in the cartridge slot.
pub fn init(self: *Gameboy, allocator: std.mem.Allocator) !void {
    self.mmu = try Mmu.init(allocator);
    self.powered_on = false;
    try self.reset();
}

/// Doesn't free the cart, that belongs to whoever "inserted" it.
pub fn deinit(self: *Gameboy) void {
    self.mmu.deinit();
}

/// Push a cart into the slot. It stays owned by the caller, and has to stay alive
/// until it's ejected. On a DMG the power switch physically locks the cart in, so
/// this only works while the power is off.
pub fn insertCart(self: *Gameboy, cart: *Cart) !void {
    if (self.powered_on) return error.CartLocked;
    if (self.mmu.cart != null) return error.SlotOccupied;
    self.mmu.cart = cart;
}

/// Pull the cart out of the slot and hand it back, null if the slot was empty.
/// Like inserting, this only works while the power is off.
pub fn ejectCart(self: *Gameboy) !?*Cart {
    if (self.powered_on) return error.CartLocked;
    const cart = self.mmu.cart;
    self.mmu.cart = null;
    return cart;
}

/// The cart currently in the slot, if any.
pub fn insertedCart(self: *const Gameboy) ?*Cart {
    return self.mmu.cart;
}

/// Flip the power switch on. Works with an empty slot too like the real thing.
pub fn powerOn(self: *Gameboy, options: Options) !void {
    if (self.powered_on) return;

    try self.reset();
    self.mmu.bootrom = options.bootrom;
    self.cpu.fixed = options.fixed;
    if (self.mmu.cart) |cart| {
        cart.powerOn();
    }
    if (options.skip_bootrom) {
        self.cpu.setup();
        self.ppu.setup();
        self.mmu.apu.setup();
    }
    self.powered_on = true;
}

/// Flip the power switch off. Nothing runs until it's switched back on.
pub fn powerOff(self: *Gameboy) void {
    self.powered_on = false;
}

pub fn isPoweredOn(self: *const Gameboy) bool {
    return self.powered_on;
}

/// Everything back to how it is when the console runs `powerOn`.
fn reset(self: *Gameboy) !void {
    self.mmu.reset();
    self.cpu = try Cpu.init(&self.mmu);
    self.ppu = try Ppu.init(&self.mmu);
    // the CPU runs the PPU with every M-cycle it spends
    self.cpu.ppu = &self.ppu;
}

/// Writes everything about the console and its cart as they are now, for `loadState` to put back.
pub fn saveState(self: *const Gameboy, allocator: std.mem.Allocator, w: *std.Io.Writer, now: i64) savestate.SaveError!void {
    return savestate.save(allocator, w, self, now);
}

/// Puts the console and its cart back the way `saveState` found them, with the same cart in.
pub fn loadState(self: *Gameboy, allocator: std.mem.Allocator, state: []const u8, now: i64) savestate.LoadError!void {
    return savestate.load(allocator, self, state, now);
}

/// Bytes sent over the serial port
/// The caller must print/consume them before calling `clearSerial()`
pub fn serialOutput(self: *Gameboy) []const u8 {
    return self.mmu.serial.out.items;
}

pub fn clearSerial(self: *Gameboy) void {
    self.mmu.serial.out.clearRetainingCapacity();
}

/// The buttons held down. Whenever they change, or every frame
pub fn setButtons(self: *Gameboy, held: std.EnumSet(Button)) void {
    self.mmu.setButtons(held);
}

/// The sample rate the sound comes out at, 0 for none, which is the default
pub fn setSampleRate(self: *Gameboy, rate: u32) void {
    self.mmu.apu.setSampleRate(rate);
}

/// Sound made since `clearAudio()`, at the sample rate. Only so much is kept, so they need taking
/// after every frame or so.
pub fn audioFrames(self: *Gameboy) []const AudioFrame {
    return self.mmu.apu.samples[0..self.mmu.apu.sample_count];
}

pub fn clearAudio(self: *Gameboy) void {
    self.mmu.apu.sample_count = 0;
}

pub fn tick(self: *Gameboy, delta_sec: f32) void {
    if (!self.powered_on) return;

    const ticks_to_run = @as(usize, @intFromFloat(delta_sec * MasterClock));
    var ticks_ran: usize = 0;

    while (ticks_ran < ticks_to_run) {
        ticks_ran += self.step();
    }
}

pub fn tickOneFrame(self: *Gameboy) void {
    if (!self.powered_on) return;

    var ticks_ran: usize = 0;
    while (ticks_ran < Ppu.TicksPerFrame) {
        ticks_ran += self.step();
    }
}

/// Runs one CPU instruction and moves the timer and PPU on by the same amount.
/// Returns how many ticks it took.
pub fn step(self: *Gameboy) usize {
    std.debug.assert(self.powered_on);
    return self.cpu.tick();
}

const testing = std.testing;

/// A ROM image of a number of 16 KiB `banks`, where every byte of bank N is N, apart from the header.
fn testRom(comptime banks: usize, cart_type: Cart.CartType, ram_size: u8) [banks * 0x4000]u8 {
    var rom: [banks * 0x4000]u8 = undefined;
    for (0..banks) |bank| {
        @memset(rom[bank * 0x4000 ..][0..0x4000], @intCast(bank));
    }
    rom[0x0147] = @backingInt(cart_type);
    rom[0x0149] = ram_size;
    return rom;
}

test "the cart is locked in while the power is on" {
    var rom = testRom(2, .rom_only, 0x00);
    var cart = try Cart.init(testing.allocator, &rom);
    defer cart.deinit();
    var other = try Cart.init(testing.allocator, &rom);
    defer other.deinit();

    var gameboy: Gameboy = undefined;
    try gameboy.init(testing.allocator);
    defer gameboy.deinit();

    try gameboy.insertCart(&cart);
    try testing.expectError(error.SlotOccupied, gameboy.insertCart(&other));

    try gameboy.powerOn(.{});
    try testing.expectError(error.CartLocked, gameboy.ejectCart());

    gameboy.powerOff();
    try testing.expectEqual(&cart, try gameboy.ejectCart());
    try testing.expectEqual(null, try gameboy.ejectCart());
    try testing.expectEqual(null, gameboy.insertedCart());
}

test "an empty slot reads as 0xFF" {
    var gameboy: Gameboy = undefined;
    try gameboy.init(testing.allocator);
    defer gameboy.deinit();
    try gameboy.powerOn(.{});

    try testing.expectEqual(bootrom.default[0], gameboy.mmu.read(0x0000)); // the bootrom is still there
    try testing.expectEqual(0xFF, gameboy.mmu.read(0x0104));
    try testing.expectEqual(0xFF, gameboy.mmu.read(0x4000));
    try testing.expectEqual(0xFF, gameboy.mmu.read(0xA000));
}

test "the bootrom it's given sits over the cart until it writes to BANK" {
    var rom = testRom(2, .rom_only, 0x00);
    var cart = try Cart.init(testing.allocator, &rom);
    defer cart.deinit();

    // nops, then `ld a, $01` and `ldh (BANK), a` as the last 2 instructions, like the DMG's
    var nops: Bootrom = @splat(0x00);
    nops[0xFC..].* = .{ 0x3E, 0x01, 0xE0, 0x50 };

    var gameboy: Gameboy = undefined;
    try gameboy.init(testing.allocator);
    defer gameboy.deinit();
    try gameboy.insertCart(&cart);
    try gameboy.powerOn(.{ .bootrom = nops });
    try testing.expectEqual(0x3E, gameboy.mmu.read(0x00FC));

    while (gameboy.cpu.reg.pc != 0x0100) _ = gameboy.step();
    try testing.expectEqual(0x00, gameboy.mmu.read(0x00FC)); // the cart's, every byte of bank 0 is 0

    // a power cycle puts it back
    gameboy.powerOff();
    try gameboy.powerOn(.{ .bootrom = nops });
    try testing.expectEqual(0x3E, gameboy.mmu.read(0x00FC));
}

test "skipping the bootrom still leaves the cart's logo in VRAM, and the (r)" {
    var rom = testRom(2, .rom_only, 0x00);
    rom[0x0104] = 0xCE; // the logo's first byte, 1100 and 1110
    var cart = try Cart.init(testing.allocator, &rom);
    defer cart.deinit();

    var gameboy: Gameboy = undefined;
    try gameboy.init(testing.allocator);
    defer gameboy.deinit();
    try gameboy.insertCart(&cart);
    try gameboy.powerOn(.{ .skip_bootrom = true });

    // tile 1's first 4 rows, the pixels doubled, in the low bit plane
    try testing.expectEqualSlices(u8, &.{ 0xF0, 0x00, 0xF0, 0x00, 0xFC, 0x00, 0xFC, 0x00 }, gameboy.mmu.mem[0x8010..0x8018]);
    try testing.expectEqual(0x3C, gameboy.mmu.mem[0x8190]); // the ®'s top row, tile 0x19
    try testing.expectEqual(1, gameboy.mmu.mem[0x9904]);
    try testing.expectEqual(0x19, gameboy.mmu.mem[0x9910]);
    try testing.expectEqual(24, gameboy.mmu.mem[0x992F]);
}

test "power cycling resets the mapper, and RAM survives only with a battery" {
    inline for (.{ .{ .mbc1_ram, false }, .{ .mbc1_ram_battery, true } }) |case| {
        const cart_type, const battery = case;
        var rom = testRom(4, cart_type, 0x02); // 8 KiB of RAM
        var cart = try Cart.init(testing.allocator, &rom);
        defer cart.deinit();

        var gameboy: Gameboy = undefined;
        try gameboy.init(testing.allocator);
        defer gameboy.deinit();
        try gameboy.insertCart(&cart);
        try gameboy.powerOn(.{ .skip_bootrom = true });

        try testing.expectEqual(1, gameboy.mmu.read(0x4000));
        gameboy.mmu.write(0x2000, 3); // switch to bank 3
        try testing.expectEqual(3, gameboy.mmu.read(0x4000));
        gameboy.mmu.write(0x0000, 0x0A); // enable RAM
        gameboy.mmu.write(0xA000, 0x42);

        gameboy.powerOff();
        try gameboy.powerOn(.{ .skip_bootrom = true });

        try testing.expectEqual(1, gameboy.mmu.read(0x4000));
        try testing.expectEqual(0xFF, gameboy.mmu.read(0xA000)); // RAM is disabled again
        gameboy.mmu.write(0x0000, 0x0A);
        try testing.expectEqual(if (battery) 0x42 else 0x00, gameboy.mmu.read(0xA000));
    }
}

test "a read happens in its own M-cycle, after the timer and PPU have caught up to it" {
    // DIV is the top byte of a counter that goes up every T-cycle. `ldh a,(DIV)` reads it in its
    // third M-cycle, so it sees the counter 12 T-cycles on from the start of the instruction.
    inline for (.{ .{ 0x0100 - 12, 0x01 }, .{ 0x0100 - 13, 0x00 } }) |case| {
        const counter, const div = case;
        var rom = testRom(2, .rom_only, 0x00);
        rom[0x0100..0x0102].* = .{ 0xF0, 0x04 }; // ldh a, (DIV)
        var cart = try Cart.init(testing.allocator, &rom);
        defer cart.deinit();

        var gameboy: Gameboy = undefined;
        try gameboy.init(testing.allocator);
        defer gameboy.deinit();
        try gameboy.insertCart(&cart);
        try gameboy.powerOn(.{ .skip_bootrom = true });

        gameboy.mmu.timer.counter = counter;
        try testing.expectEqual(12, gameboy.step());
        try testing.expectEqual(div, gameboy.cpu.reg.read(.A));
    }
}

test "a ROM too small to have a header isn't a cart" {
    const rom: [0x100]u8 = @splat(0);
    try testing.expectError(error.RomTooSmall, Cart.init(testing.allocator, &rom));
}
