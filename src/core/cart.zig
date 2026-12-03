//! A Gameboy cart. ROM, RAM (if any) and the MBC in front of them.
//!
//! Like a real cart it exists on its own, it gets inserted into and ejected from a Gameboy
//! and keeps its RAM in between. Whoever creates it owns its memory, and must keep it alive
//! while it is inserted into a Gameboy's slot.

const std = @import("std");

const Mbc = @import("./mbc.zig").Mbc;
const Mbc2 = @import("./mbc.zig").Mbc2;
const Rtc = @import("./mbc.zig").Rtc;
const Region = @import("./memory.zig").Region;
const RomBankSize = @import("./mbc.zig").RomBankSize;
const RamBankSize = @import("./mbc.zig").RamBankSize;

pub const Cart = @This();

/// Laid out the way it is in the ROM, `Field` says where each part is
pub const CartHeader = extern struct {
    entry_point: [4]u8,
    logo: [48]u8,
    title: [15]u8,
    cgb_flag: u8,
    new_licensee_code: [2]u8,
    sgb_flag: u8,
    cart_type: CartType,
    rom_size: u8,
    ram_size: u8,
    destination_code: u8,
    old_licensee_code: u8,
    mask_rom_version: u8,
    header_checksum: u8,
    global_checksum: [2]u8,

    /// The header's parts, each named like its field
    pub const Field = enum {
        entry_point,
        logo,
        title,
        cgb_flag,
        new_licensee_code,
        sgb_flag,
        cart_type,
        rom_size,
        ram_size,
        destination_code,
        old_licensee_code,
        mask_rom_version,
        header_checksum,
        global_checksum,

        /// First and last address in the ROM
        /// https://gbdev.io/pandocs/The_Cartridge_Header.html
        pub fn range(self: Field) struct { u16, u16 } {
            return switch (self) {
                .entry_point => .{ 0x0100, 0x0103 },
                .logo => .{ 0x0104, 0x0133 },
                // newer carts have a manufacturer code in its last 4 bytes
                .title => .{ 0x0134, 0x0142 },
                .cgb_flag => .{ 0x0143, 0x0143 },
                .new_licensee_code => .{ 0x0144, 0x0145 },
                .sgb_flag => .{ 0x0146, 0x0146 },
                .cart_type => .{ 0x0147, 0x0147 },
                .rom_size => .{ 0x0148, 0x0148 },
                .ram_size => .{ 0x0149, 0x0149 },
                .destination_code => .{ 0x014A, 0x014A },
                .old_licensee_code => .{ 0x014B, 0x014B },
                .mask_rom_version => .{ 0x014C, 0x014C },
                .header_checksum => .{ 0x014D, 0x014D },
                .global_checksum => .{ 0x014E, 0x014F },
            };
        }
    };

    /// Where it starts in the ROM
    pub const start = Field.entry_point.range()[0];

    // each field is where its range says, they follow on from each other
    comptime {
        for (std.enums.values(Field)) |field| {
            const first, const last = field.range();
            const name = @tagName(field);
            std.debug.assert(start + @offsetOf(CartHeader, name) == first);
            std.debug.assert(@sizeOf(@FieldType(CartHeader, name)) == last - first + 1);
        }
        std.debug.assert(start + @sizeOf(CartHeader) == Field.global_checksum.range()[1] + 1);
    }

    pub const ColorSupport = enum {
        /// a DMG game, older carts have the title's last letter here
        none,
        /// it's in colour on a Game Boy Color, and still plays on a DMG
        enhanced,
        /// it only plays on a Game Boy Color
        only,

        /// https://gbdev.io/pandocs/The_Cartridge_Header.html#0143--cgb-flag
        pub fn of(cgb_flag: u8) ColorSupport {
            return switch (cgb_flag & 0xC0) {
                0xC0 => .only,
                0x80 => .enhanced,
                else => .none,
            };
        }
    };

    /// https://gbdev.io/pandocs/The_Cartridge_Header.html#0146--sgb-flag
    pub fn supportsSgb(self: *const CartHeader) bool {
        return self.sgb_flag == 0x03;
    }

    /// Who published it, a two-character code since the SGB, a byte before that
    pub const Licensee = union(enum) {
        new: *const [2]u8,
        old: u8,

        /// The old code is 0x33 when the new one's in use
        /// https://gbdev.io/pandocs/The_Cartridge_Header.html#014b--old-licensee-code
        pub fn of(header: *const CartHeader) Licensee {
            return if (header.old_licensee_code == 0x33) .{ .new = &header.new_licensee_code } else .{ .old = header.old_licensee_code };
        }
    };

    /// How much ROM the header says there is, null for a size it doesn't know
    /// https://gbdev.io/pandocs/The_Cartridge_Header.html#0148--rom-size
    pub fn romBytes(self: *const CartHeader) ?usize {
        return if (self.rom_size <= 0x08) @as(usize, 32 * 1024) << @intCast(self.rom_size) else null;
    }

    /// How much RAM the header says there is, null for a size it doesn't know. 0x01's unused,
    /// though some docs say it's 2 KiB.
    /// https://gbdev.io/pandocs/The_Cartridge_Header.html#0149--ram-size
    pub fn ramBytes(self: *const CartHeader) ?usize {
        return switch (self.ram_size) {
            0x00 => 0,
            0x02 => 8 * 1024,
            0x03 => 32 * 1024,
            0x04 => 128 * 1024,
            0x05 => 64 * 1024,
            else => null,
        };
    }
};

allocator: std.mem.Allocator,
// our own copy of the ROM, padded out to whole 16 KiB banks
rom: []u8,
// external RAM, empty if the cart has none
ram: []u8,
// RAM is kept alive by a battery while the power is off
battery: bool,
header: *const CartHeader,
mbc: Mbc,
/// what the battery keeps has been written since it was last saved, null when it hasn't
unsaved: ?Unsaved = null,

/// How long it's been since what the battery keeps was written to, in M-cycles
const Unsaved = struct {
    since_first: u32 = 0,
    since_last: u32 = 0,
};

/// Once the game's written nothing for this many M-cycles (a second) it's done writing for now
pub const QuietCycles = Rtc.CyclesPerSecond;
/// A game that never stops writing still needs saving after this many (10 seconds)
pub const MaxUnsavedCycles = 10 * Rtc.CyclesPerSecond;

// Make a cart out of a ROM image. The cart keeps its own copy, so `rom_data` can be freed.
pub fn init(allocator: std.mem.Allocator, rom_data: []const u8) !Cart {
    if (rom_data.len < CartHeader.start + @sizeOf(CartHeader)) {
        return error.RomTooSmall;
    }

    // at least the two banks the console can see at once, missing bytes read as 0xFF
    const bank_count = @max(2, std.math.divCeil(usize, rom_data.len, RomBankSize) catch unreachable);
    const rom = try allocator.alloc(u8, bank_count * RomBankSize);
    errdefer allocator.free(rom);
    @memcpy(rom[0..rom_data.len], rom_data);
    @memset(rom[rom_data.len..], 0xFF);

    const header: *const CartHeader = @ptrCast(&rom[CartHeader.start]);
    const hardware = try CartHardware.fromType(header.cart_type);

    // MBC2's RAM is in the mapper, the header says there's none
    const ram_size: usize = if (!hardware.ram) 0 else switch (hardware.mbc) {
        .Mbc2 => Mbc2.RamSize,
        else => ramSize(header),
    };
    const ram = try allocator.alloc(u8, ram_size);
    errdefer allocator.free(ram);
    @memset(ram, 0);

    return Cart{
        .allocator = allocator,
        .rom = rom,
        .ram = ram,
        .battery = hardware.battery,
        .header = header,
        .mbc = Mbc.init(hardware.mbc, rom, ram, .{ .timer = hardware.timer, .rumble = hardware.rumble }),
    };
}

/// The title from the header, up to the padding at its end (or the first byte that isn't
/// printable ASCII, newer carts reuse the last few bytes for other things)
pub fn title(self: *const Cart) []const u8 {
    const bytes = &self.header.title;
    var len: usize = 0;
    while (len < bytes.len and std.ascii.isPrint(bytes[len])) len += 1;
    return std.mem.trimEnd(u8, bytes[0..len], " ");
}

pub fn deinit(self: *Cart) void {
    self.allocator.free(self.ram);
    self.allocator.free(self.rom);
}

// The cart gets its power from the console. RAM without a battery loses
// whatever was in it.
pub fn powerOn(self: *Cart) void {
    self.mbc.reset();
    if (!self.battery) {
        @memset(self.ram, 0);
    }
}

pub fn read(self: *Cart, addr: u16) u8 {
    return self.mbc.read(addr);
}

pub fn write(self: *Cart, addr: u16, value: u8) void {
    self.mbc.write(addr, value);
    // the RAM's at A000-BFFF, and so's MBC3's clock
    if (self.battery and Region.of(addr) == .cart_ram) {
        if (self.unsaved) |*unsaved| unsaved.since_last = 0 else self.unsaved = .{};
    }
}

/// An M-cycle's gone by, for MBC3's clock, and to tell when the game's done writing
pub fn tick(self: *Cart) void {
    self.mbc.tick();
    if (self.unsaved) |*unsaved| {
        unsaved.since_first +|= 1;
        unsaved.since_last +|= 1;
    }
}

/// The game's written to what the battery keeps, and it's done: it's written nothing more for a
/// second. That's not only when it saves, games use the RAM for more than that (Pokémon Gold uses
/// some as scratch space whenever a menu opens). One that keeps on writing needs saving every 10
/// seconds anyway.
pub fn needsSaving(self: *const Cart) bool {
    const unsaved = self.unsaved orelse return false;
    return unsaved.since_last >= QuietCycles or unsaved.since_first >= MaxUnsavedCycles;
}

/// Writes what the battery keeps alive, in the .sav other emulators use: the RAM as it is, then
/// MBC3's clock. `now` is the Unix time, for the clock to catch up from when it's put back.
/// It counts as saved from then on, written out or not.
pub fn save(self: *Cart, w: *std.Io.Writer, now: i64) std.Io.Writer.Error!void {
    std.debug.assert(self.battery);
    self.unsaved = null;
    try w.writeAll(self.ram);
    if (self.mbc.rtc()) |rtc| try rtc.save(w, now);
}

/// Puts back what `save` wrote, or another emulator did. The clock catches up on the time since.
/// A save for a different amount of RAM has as much of it put back as fits, and a clock that's
/// missing from it starts at 0.
pub fn restore(self: *Cart, bytes: []const u8, now: i64) void {
    std.debug.assert(self.battery);
    var ram = bytes;
    if (self.mbc.rtc()) |rtc| {
        // the clock's after the RAM, which comes in whole banks
        const clock = bytes.len % RamBankSize;
        if (clock == Rtc.SaveSize or clock == Rtc.OldSaveSize) {
            ram = bytes[0 .. bytes.len - clock];
            rtc.restore(bytes[ram.len..], now);
        } else std.log.warn("the save has no clock in it", .{});
    }
    if (ram.len != self.ram.len) std.log.warn("the save has {} bytes of RAM, the cart has {}", .{ ram.len, self.ram.len });
    const n = @min(ram.len, self.ram.len);
    @memcpy(self.ram[0..n], ram[0..n]);
    @memset(self.ram[n..], 0);
}

/// What's on the cart's board, it can be anything, so it's non-exhaustive
/// https://gbdev.io/pandocs/The_Cartridge_Header.html#0147--cartridge-type
pub const CartType = enum(u8) {
    rom_only = 0x00,
    mbc1 = 0x01,
    mbc1_ram = 0x02,
    mbc1_ram_battery = 0x03,
    mbc2 = 0x05,
    mbc2_battery = 0x06,
    rom_ram = 0x08,
    rom_ram_battery = 0x09,
    mmm01 = 0x0B,
    mmm01_ram = 0x0C,
    mmm01_ram_battery = 0x0D,
    mbc3_timer_battery = 0x0F,
    mbc3_timer_ram_battery = 0x10,
    mbc3 = 0x11,
    mbc3_ram = 0x12,
    mbc3_ram_battery = 0x13,
    mbc5 = 0x19,
    mbc5_ram = 0x1A,
    mbc5_ram_battery = 0x1B,
    mbc5_rumble = 0x1C,
    mbc5_rumble_ram = 0x1D,
    mbc5_rumble_ram_battery = 0x1E,
    mbc6 = 0x20,
    mbc7_sensor_rumble_ram_battery = 0x22,
    pocket_camera = 0xFC,
    bandai_tama5 = 0xFD,
    huc3 = 0xFE,
    huc1_ram_battery = 0xFF,
    _,

    /// What Pan Docs calls it, null for a type it doesn't know
    pub fn name(self: CartType) ?[]const u8 {
        return switch (self) {
            .rom_only => "ROM ONLY",
            .mbc1 => "MBC1",
            .mbc1_ram => "MBC1+RAM",
            .mbc1_ram_battery => "MBC1+RAM+BATTERY",
            .mbc2 => "MBC2",
            .mbc2_battery => "MBC2+BATTERY",
            .rom_ram => "ROM+RAM",
            .rom_ram_battery => "ROM+RAM+BATTERY",
            .mmm01 => "MMM01",
            .mmm01_ram => "MMM01+RAM",
            .mmm01_ram_battery => "MMM01+RAM+BATTERY",
            .mbc3_timer_battery => "MBC3+TIMER+BATTERY",
            .mbc3_timer_ram_battery => "MBC3+TIMER+RAM+BATTERY",
            .mbc3 => "MBC3",
            .mbc3_ram => "MBC3+RAM",
            .mbc3_ram_battery => "MBC3+RAM+BATTERY",
            .mbc5 => "MBC5",
            .mbc5_ram => "MBC5+RAM",
            .mbc5_ram_battery => "MBC5+RAM+BATTERY",
            .mbc5_rumble => "MBC5+RUMBLE",
            .mbc5_rumble_ram => "MBC5+RUMBLE+RAM",
            .mbc5_rumble_ram_battery => "MBC5+RUMBLE+RAM+BATTERY",
            .mbc6 => "MBC6",
            .mbc7_sensor_rumble_ram_battery => "MBC7+SENSOR+RUMBLE+RAM+BATTERY",
            .pocket_camera => "POCKET CAMERA",
            .bandai_tama5 => "BANDAI TAMA5",
            .huc3 => "HuC3",
            .huc1_ram_battery => "HuC1+RAM+BATTERY",
            _ => null,
        };
    }
};

/// What's actually on the board, according to the cart type in the header
/// https://gbdev.io/pandocs/The_Cartridge_Header.html#0147--cartridge-type
const CartHardware = struct {
    mbc: Mbc.Kind,
    ram: bool = false,
    battery: bool = false,
    /// MBC3's real-time clock
    timer: bool = false,
    /// MBC5's rumble motor
    rumble: bool = false,

    fn fromType(cart_type: CartType) !CartHardware {
        return switch (cart_type) {
            .rom_only => .{ .mbc = .None },
            .mbc1 => .{ .mbc = .Mbc1 },
            .mbc1_ram => .{ .mbc = .Mbc1, .ram = true },
            .mbc1_ram_battery => .{ .mbc = .Mbc1, .ram = true, .battery = true },
            .mbc2 => .{ .mbc = .Mbc2, .ram = true },
            .mbc2_battery => .{ .mbc = .Mbc2, .ram = true, .battery = true },
            .rom_ram => .{ .mbc = .None, .ram = true },
            .rom_ram_battery => .{ .mbc = .None, .ram = true, .battery = true },
            .mbc3_timer_battery => .{ .mbc = .Mbc3, .timer = true, .battery = true },
            .mbc3_timer_ram_battery => .{ .mbc = .Mbc3, .timer = true, .ram = true, .battery = true },
            .mbc3 => .{ .mbc = .Mbc3 },
            .mbc3_ram => .{ .mbc = .Mbc3, .ram = true },
            .mbc3_ram_battery => .{ .mbc = .Mbc3, .ram = true, .battery = true },
            .mbc5 => .{ .mbc = .Mbc5 },
            .mbc5_ram => .{ .mbc = .Mbc5, .ram = true },
            .mbc5_ram_battery => .{ .mbc = .Mbc5, .ram = true, .battery = true },
            .mbc5_rumble => .{ .mbc = .Mbc5, .rumble = true },
            .mbc5_rumble_ram => .{ .mbc = .Mbc5, .rumble = true, .ram = true },
            .mbc5_rumble_ram_battery => .{ .mbc = .Mbc5, .rumble = true, .ram = true, .battery = true },
            else => {
                const name = std.enums.tagName(CartType, cart_type) orelse "unknown";
                std.log.info("unsupported cartridge type: 0x{X:0>2} {s}", .{ @backingInt(cart_type), name });
                return error.UnsupportedCartridge;
            },
        };
    }
};

/// The RAM on a cart whose type says it has some. Some say none in the header anyway, or a size
/// it doesn't know, they get a bank.
fn ramSize(header: *const CartHeader) usize {
    const bytes = header.ramBytes() orelse 0;
    return if (bytes == 0) RamBankSize else bytes;
}

test "what the header says about the cart" {
    var header = std.mem.zeroes(CartHeader);
    try std.testing.expectEqual(.none, CartHeader.ColorSupport.of(header.cgb_flag));
    try std.testing.expect(!header.supportsSgb());
    try std.testing.expectEqual(32 * 1024, header.romBytes());
    try std.testing.expectEqual(0, header.ramBytes());
    try std.testing.expectEqual(CartHeader.Licensee{ .old = 0 }, CartHeader.Licensee.of(&header));

    header.cgb_flag = 0x80;
    header.sgb_flag = 0x03;
    header.rom_size = 0x06;
    header.ram_size = 0x03;
    header.old_licensee_code = 0x33;
    header.new_licensee_code = "01".*;
    try std.testing.expectEqual(.enhanced, CartHeader.ColorSupport.of(header.cgb_flag));
    try std.testing.expect(header.supportsSgb());
    try std.testing.expectEqual(2 * 1024 * 1024, header.romBytes());
    try std.testing.expectEqual(32 * 1024, header.ramBytes());
    try std.testing.expectEqualStrings("01", CartHeader.Licensee.of(&header).new);

    header.cgb_flag = 0xC0;
    header.rom_size = 0x52; // 1.1 MiB in unofficial docs, no cart's known to say it
    header.ram_size = 0x01;
    try std.testing.expectEqual(.only, CartHeader.ColorSupport.of(header.cgb_flag));
    try std.testing.expectEqual(null, header.romBytes());
    try std.testing.expectEqual(null, header.ramBytes());
    try std.testing.expectEqual(8 * 1024, ramSize(&header));
}

/// A 32 KiB ROM image with nothing in it but the cart's type and RAM size
fn testRom(cart_type: CartType, ram_size: u8) [2 * RomBankSize]u8 {
    var rom: [2 * RomBankSize]u8 = @splat(0);
    rom[CartHeader.Field.cart_type.range()[0]] = @backingInt(cart_type);
    rom[CartHeader.Field.ram_size.range()[0]] = ram_size;
    return rom;
}

test "a save is the RAM as it is, then the clock, and it's put back from that" {
    var rom = testRom(.mbc3_timer_ram_battery, 0x03); // 32 KiB of RAM
    var cart = try Cart.init(std.testing.allocator, &rom);
    defer cart.deinit();
    for (cart.ram, 0..) |*byte, i| byte.* = @truncate(i * 7);
    cart.mbc.rtc().?.write(.hours, 5);

    var bytes: [32 * 1024 + Rtc.SaveSize]u8 = undefined;
    var w: std.Io.Writer = .fixed(&bytes);
    try cart.save(&w, 1000);
    try std.testing.expectEqual(bytes.len, w.end);
    try std.testing.expectEqualSlices(u8, cart.ram, bytes[0..cart.ram.len]);

    var other = try Cart.init(std.testing.allocator, &rom);
    defer other.deinit();
    other.restore(&bytes, 1000 + 60);
    try std.testing.expectEqualSlices(u8, cart.ram, other.ram);
    try std.testing.expectEqual(Rtc.Counters{ .hours = 5, .minutes = 1 }, other.mbc.rtc().?.live);

    // old VBA's clock is 4 bytes shorter
    var old = try Cart.init(std.testing.allocator, &rom);
    defer old.deinit();
    old.restore(bytes[0 .. bytes.len - 4], 1000);
    try std.testing.expectEqualSlices(u8, cart.ram, old.ram);
    try std.testing.expectEqual(5, old.mbc.rtc().?.live.hours);
}

test "a save without a clock is just the RAM, and a clock without RAM is just the clock" {
    var rom = testRom(.mbc1_ram_battery, 0x02);
    var cart = try Cart.init(std.testing.allocator, &rom);
    defer cart.deinit();
    cart.ram[0x1FFF] = 0x42;
    var bytes: [8 * 1024]u8 = undefined;
    var w: std.Io.Writer = .fixed(&bytes);
    try cart.save(&w, 0);
    try std.testing.expectEqual(bytes.len, w.end);
    try std.testing.expectEqual(0x42, bytes[0x1FFF]);

    var clock_rom = testRom(.mbc3_timer_battery, 0x00);
    var clock = try Cart.init(std.testing.allocator, &clock_rom);
    defer clock.deinit();
    var clock_bytes: [Rtc.SaveSize]u8 = undefined;
    w = .fixed(&clock_bytes);
    try clock.save(&w, 0);
    try std.testing.expectEqual(clock_bytes.len, w.end);
}

test "a save for a different amount of RAM has as much put back as fits" {
    var rom = testRom(.mbc5_ram_battery, 0x02); // 8 KiB
    var cart = try Cart.init(std.testing.allocator, &rom);
    defer cart.deinit();
    std.testing.log_level = .err; // it warns about it

    cart.restore(&@as([16 * 1024]u8, @splat(0xAB)), 0);
    try std.testing.expect(std.mem.allEqual(u8, cart.ram, 0xAB));

    cart.restore(&@as([100]u8, @splat(0xCD)), 0);
    try std.testing.expect(std.mem.allEqual(u8, cart.ram[0..100], 0xCD));
    try std.testing.expect(std.mem.allEqual(u8, cart.ram[100..], 0));
}

test "a cart needs saving once the game's done writing to its RAM, or every so often if it never is" {
    const second = QuietCycles;
    var rom = testRom(.mbc1_ram_battery, 0x02);
    var cart = try Cart.init(std.testing.allocator, &rom);
    defer cart.deinit();

    cart.write(0x0000, 0x0A); // switching the RAM on isn't saving anything
    for (0..2 * second) |_| cart.tick();
    try std.testing.expect(!cart.needsSaving());

    cart.write(0xA000, 0x42);
    for (0..second - 1) |_| cart.tick();
    try std.testing.expect(!cart.needsSaving());
    cart.tick();
    try std.testing.expect(cart.needsSaving());

    var bytes: [8 * 1024]u8 = undefined;
    var w: std.Io.Writer = .fixed(&bytes);
    try cart.save(&w, 0);
    try std.testing.expect(!cart.needsSaving());

    // a game that writes all the time
    for (0..MaxUnsavedCycles) |i| {
        if (i % 1000 == 0) cart.write(0xA000, @truncate(i));
        try std.testing.expect(!cart.needsSaving());
        cart.tick();
    }
    try std.testing.expect(cart.needsSaving());

    // a cart without a battery has nothing to save
    var plain_rom = testRom(.mbc1_ram, 0x02);
    var plain = try Cart.init(std.testing.allocator, &plain_rom);
    defer plain.deinit();
    plain.write(0x0000, 0x0A);
    plain.write(0xA000, 0x42);
    for (0..2 * second) |_| plain.tick();
    try std.testing.expect(!plain.needsSaving());
}
