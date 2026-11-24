const std = @import("std");

const Mbc = @import("./mbc.zig").Mbc;

const LogoSize = 48;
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
    cart_type: u8, // 0x0147
    rom_size: u8, // 0x0148
    ram_size: u8, // 0x0149
    destination_code: u8, // 0x014A
    old_licensee_code: u8, // 0x014B
    mask_rom_version: u8, // 0x014C
    header_checksum: u8, // 0x014D
    global_checksum: [2]u8, // 0x014E - 0x014F
};

/// A Gameboy cart. ROM, RAM (if any) and the MBC in front of them.
///
/// Like a real cart it exists on its own, it gets inserted into and ejected from a Gameboy
/// and keeps its RAM in between. Whoever creates owns it's memory, and must keep it alive
/// while it is insertedd into a Gameboy's slot.
pub const Cart = struct {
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
        std.debug.print("Cart size {} bytes\n", .{rom_data.len});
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

        const ram = try allocator.alloc(u8, if (hardware.ram) ramSize(header.ram_size) else 0);
        errdefer allocator.free(ram);
        @memset(ram, 0);

        return Cart{
            .allocator = allocator,
            .rom = rom,
            .ram = ram,
            .battery = hardware.battery,
            .header = header,
            .mbc = Mbc.init(hardware.mbc, rom, ram),
        };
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
            self.header.cart_type,
        });
    }
};

/// What's actually on the board, according to the cart type in the header
/// https://gbdev.io/pandocs/The_Cartridge_Header.html#0147--cartridge-type
const CartHardware = struct {
    mbc: Mbc.Kind,
    ram: bool = false,
    battery: bool = false,

    fn fromType(cart_type: u8) !CartHardware {
        return switch (cart_type) {
            0x00 => .{ .mbc = .None },
            0x01 => .{ .mbc = .Mbc1 },
            0x02 => .{ .mbc = .Mbc1, .ram = true },
            0x03 => .{ .mbc = .Mbc1, .ram = true, .battery = true },
            else => {
                std.debug.print("Unsupported cartridge type: 0x{X:0>2}\n", .{cart_type});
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
        // 0x00, or 0x01 (unused): some carts, including a couple of blargg's tests,
        // say they have RAM in the cart type but 0 here, so give them a bank anyway
        else => 8 * 1024,
    };
}

const LogoBitmap = [LogoSize]u8{
    0xCE, 0xED, 0x66, 0x66, 0xCC, 0x0D, 0x00, 0x0B, 0x03, 0x73, 0x00, 0x83, 0x00, 0x0C, 0x00, 0x0D,
    0x00, 0x08, 0x11, 0x1F, 0x88, 0x89, 0x00, 0x0E, 0xDC, 0xCC, 0x6E, 0xE6, 0xDD, 0xDD, 0xD9, 0x99,
    0xBB, 0xBB, 0x67, 0x63, 0x6E, 0x0E, 0xEC, 0xCC, 0xDD, 0xDC, 0x99, 0x9F, 0xBB, 0xB9, 0x33, 0x3E,
};
