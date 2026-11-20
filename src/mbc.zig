const std = @import("std");
const Cart = @import("./cart.zig").Cart;

const RomBankSize = 0x4000; // 16 KiB
const RamBankSize = 0x2000; // 8 KiB

pub const Mbc = union(enum) {
    None: MbcNone,
    Mbc1: Mbc1,

    // https://gbdev.io/pandocs/The_Cartridge_Header.html#0147--cartridge-type
    pub fn init(cart: *const Cart) !Mbc {
        return switch (cart.header.cart_type) {
            0x00 => Mbc{ .None = MbcNone.init(cart.rom) },
            0x01...0x03 => Mbc{ .Mbc1 = Mbc1.init(cart.rom) },
            else => {
                std.debug.print("Unsupported cartridge type: 0x{X:0>2}\n", .{cart.header.cart_type});
                return error.UnsupportedCartridge;
            },
        };
    }

    pub fn read(self: *Mbc, addr: u16) u8 {
        // std.debug.print("MBC.read() dispatched to: {s}\n", .{@tagName(self.*)});
        return switch (self.*) {
            inline else => |*m| return m.read(addr),
        };
    }

    pub fn write(self: *Mbc, addr: u16, value: u8) void {
        return switch (self.*) {
            inline else => |*m| return m.write(addr, value),
        };
    }
};

/// ROM only, 32 KiB, no external RAM
pub const MbcNone = struct {
    rom: []u8,

    pub fn init(rom: []u8) MbcNone {
        return MbcNone{ .rom = rom };
    }

    pub fn read(mbc: *MbcNone, addr: u16) u8 {
        switch (addr) {
            // 32Kb ROM
            0x0000...0x7FFF => {
                return mbc.rom[addr];
            },
            // no external RAM on this cart, open bus reads as 0xFF
            0xA000...0xBFFF => {
                return 0xFF;
            },
            else => {
                unreachable;
            },
        }
    }

    pub fn write(mbc: *MbcNone, addr: u16, value: u8) void {
        _ = mbc;
        _ = value;
        switch (addr) {
            // ROM is read-only, and there is no RAM to write to
            0x0000...0x7FFF, 0xA000...0xBFFF => {},
            else => {
                unreachable;
            },
        }
    }
};

/// https://gbdev.io/pandocs/MBC1.html
pub const Mbc1 = struct {
    rom: []u8,
    ram: [4 * RamBankSize]u8, // up to 32 KiB of external RAM
    ram_enabled: bool,
    /// 0x2000-0x3FFF: lower 5 bits of the ROM bank number
    rom_bank: u5,
    /// 0x4000-0x5FFF: RAM bank number, or upper 2 bits of the ROM bank number
    bank_hi: u2,
    /// 0x6000-0x7FFF: banking mode select
    mode: u1,

    pub fn init(rom: []u8) Mbc1 {
        return Mbc1{
            .rom = rom,
            .ram = @splat(0),
            .ram_enabled = false,
            .rom_bank = 1,
            .bank_hi = 0,
            .mode = 0,
        };
    }

    fn romOffset(self: *Mbc1, bank: usize, addr: u16) usize {
        // the bank number is masked to however many banks the cart actually has
        const bank_count = self.rom.len / RomBankSize;
        return (bank % bank_count) * RomBankSize + (addr % RomBankSize);
    }

    pub fn read(self: *Mbc1, addr: u16) u8 {
        switch (addr) {
            // bank 0 (or bank 0x20/0x40/0x60 in mode 1 on large carts)
            0x0000...0x3FFF => {
                const bank: usize = if (self.mode == 1) @as(usize, self.bank_hi) << 5 else 0;
                return self.rom[self.romOffset(bank, addr)];
            },
            // switchable bank
            0x4000...0x7FFF => {
                const bank: usize = (@as(usize, self.bank_hi) << 5) | self.rom_bank;
                return self.rom[self.romOffset(bank, addr)];
            },
            0xA000...0xBFFF => {
                if (!self.ram_enabled) return 0xFF;
                const bank: usize = if (self.mode == 1) self.bank_hi else 0;
                return self.ram[bank * RamBankSize + (addr - 0xA000)];
            },
            else => unreachable,
        }
    }

    pub fn write(self: *Mbc1, addr: u16, value: u8) void {
        switch (addr) {
            // writes to "ROM" are how the game talks to the mapper
            0x0000...0x1FFF => self.ram_enabled = (value & 0x0F) == 0x0A,
            0x2000...0x3FFF => {
                // bank 0 can't be selected here, 0 is treated as 1
                const bank: u5 = @truncate(value);
                self.rom_bank = if (bank == 0) 1 else bank;
            },
            0x4000...0x5FFF => self.bank_hi = @truncate(value),
            0x6000...0x7FFF => self.mode = @truncate(value),
            0xA000...0xBFFF => {
                if (!self.ram_enabled) return;
                const bank: usize = if (self.mode == 1) self.bank_hi else 0;
                self.ram[bank * RamBankSize + (addr - 0xA000)] = value;
            },
            else => unreachable,
        }
    }
};
