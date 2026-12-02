//! A Gameboy cart. ROM, RAM (if any) and the MBC in front of them.
//!
//! Like a real cart it exists on its own, it gets inserted into and ejected from a Gameboy
//! and keeps its RAM in between. Whoever creates it owns its memory, and must keep it alive
//! while it is inserted into a Gameboy's slot.

const std = @import("std");

const Mbc = @import("./mbc.zig").Mbc;
const Mbc2 = @import("./mbc.zig").Mbc2;

pub const Cart = @This();

const CartHeaderSize = 0x50;
const CartHeaderOffset = 0x0100;
const RomBankSize = 0x4000; // 16 KiB

pub const CartHeader = extern struct {
    entry_point: [4]u8, // 0x0100 - 0x0103
    logo: [48]u8, // 0x0104 - 0x0133
    title: [15]u8, // 0x0134 - 0x0143
    cgb_flag: u8, // 0x0143
    new_licensee_code: [2]u8, // 0x0144 - 0x0145
    sgb_flag: u8, // 0x0146
    cart_type: CartType, // 0x0147
    rom_size: u8, // 0x0148
    ram_size: u8, // 0x0149
    destination_code: u8, // 0x014A
    old_licensee_code: u8, // 0x014B
    mask_rom_version: u8, // 0x014C
    header_checksum: u8, // 0x014D
    global_checksum: [2]u8, // 0x014E - 0x014F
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

// Make a cart out of a ROM image. The cart keeps its own copy, so `rom_data` can be freed.
pub fn init(allocator: std.mem.Allocator, rom_data: []const u8) !Cart {
    std.log.debug("cart size {} bytes", .{rom_data.len});
    if (rom_data.len < CartHeaderOffset + CartHeaderSize) {
        return error.RomTooSmall;
    }

    // at least the two banks the console can see at once, missing bytes read as 0xFF
    const bank_count = @max(2, std.math.divCeil(usize, rom_data.len, RomBankSize) catch unreachable);
    const rom = try allocator.alloc(u8, bank_count * RomBankSize);
    errdefer allocator.free(rom);
    @memcpy(rom[0..rom_data.len], rom_data);
    @memset(rom[rom_data.len..], 0xFF);

    const header: *const CartHeader = @ptrCast(&rom[CartHeaderOffset]);
    const hardware = try CartHardware.fromType(header.cart_type);

    // MBC2's RAM is in the mapper, the header says there's none
    const ram_size: usize = if (!hardware.ram) 0 else switch (hardware.mbc) {
        .Mbc2 => Mbc2.RamSize,
        else => ramSize(header.ram_size),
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
}

/// An M-cycle's gone by. Only MBC3's clock needs to know.
pub fn tick(self: *Cart) void {
    self.mbc.tick();
}

pub fn dump(self: *const Cart) void {
    std.debug.print(
        \\  entry_point: {X}
        \\  title: {s}
        \\  cgb_flag: {X}
        \\  new_licensee_code: {X}
        \\  sgb_flag: {X}
        \\  cart_type: {X}
        \\
    , .{
        self.header.entry_point,
        self.header.title,
        self.header.cgb_flag,
        self.header.new_licensee_code,
        self.header.sgb_flag,
        @backingInt(self.header.cart_type),
    });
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

/// https://gbdev.io/pandocs/The_Cartridge_Header.html#0149--ram-size
fn ramSize(code: u8) usize {
    return switch (code) {
        0x02 => 8 * 1024,
        0x03 => 32 * 1024,
        0x04 => 128 * 1024,
        0x05 => 64 * 1024,
        // 0x00, or 0x01 (unused), some carts say they have RAM in the cart type but 0 here
        else => 8 * 1024,
    };
}
