const std = @import("std");

const RomBankSize = 0x4000; // 16 KiB
const RamBankSize = 0x2000; // 8 KiB

/// The mapper chip on the cart, it sits between the console and the cart's ROM and RAM.
/// The Cart owns the ROM and RAM, the mapper just gets to look at them.
pub const Mbc = union(enum) {
    None: MbcNone,
    Mbc1: Mbc1,

    pub const Kind = std.meta.Tag(Mbc);

    pub fn init(kind: Kind, rom: []const u8, ram: []u8) Mbc {
        return switch (kind) {
            .None => Mbc{ .None = MbcNone.init(rom) },
            .Mbc1 => Mbc{ .Mbc1 = Mbc1.init(rom, ram) },
        };
    }

    pub fn reset(self: *Mbc) void {
        switch (self.*) {
            inline else => |*m| m.reset(),
        }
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
    rom: []const u8,

    pub fn init(rom: []const u8) MbcNone {
        return MbcNone{ .rom = rom };
    }

    pub fn reset(mbc: *MbcNone) void {
        _ = mbc; // no registers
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
    rom: []const u8,
    ram: []u8, // empty if the cart has no RAM
    ram_enabled: bool,
    /// 0x2000-0x3FFF: lower 5 bits of the ROM bank number
    rom_bank: u5,
    /// 0x4000-0x5FFF: RAM bank number, or upper 2 bits of the ROM bank number
    bank_hi: u2,
    /// 0x6000-0x7FFF: banking mode select
    mode: u1,
    /// an MBC1M multi-game cart, wired to bank bits 4-5 instead of 5-6
    multicart: bool,

    pub fn init(rom: []const u8, ram: []u8) Mbc1 {
        var mbc = Mbc1{
            .rom = rom,
            .ram = ram,
            .multicart = isMulticart(rom),
            .ram_enabled = undefined,
            .rom_bank = undefined,
            .bank_hi = undefined,
            .mode = undefined,
        };
        mbc.reset();
        return mbc;
    }

    pub fn reset(self: *Mbc1) void {
        self.ram_enabled = false;
        self.rom_bank = 1;
        self.bank_hi = 0;
        self.mode = 0;
    }

    fn ramOffset(self: *Mbc1, addr: u16) usize {
        const bank: usize = if (self.mode == 1) self.bank_hi else 0;
        // carts with less than 32 KiB of RAM just see it mirrored
        return (bank * RamBankSize + (addr - 0xA000)) % self.ram.len;
    }

    /// MBC1M carts are 1 MiB of 256 KiB games, and have the next game's header in bank 0x10.
    /// https://gbdev.io/pandocs/MBC1.html#mbc1m-1-mib-multi-game-compilation-carts
    fn isMulticart(rom: []const u8) bool {
        if (rom.len != 0x100000) return false;
        const logo = rom[0x0104..0x0134];
        return std.mem.eql(u8, logo, rom[0x10 * RomBankSize + 0x0104 ..][0..logo.len]);
    }

    /// Where the 2-bit register goes in the bank number. An MBC1M only uses 4 bits of the main
    /// one, though all 5 still count for 0 meaning 1.
    fn bankHi(self: *const Mbc1) usize {
        return @as(usize, self.bank_hi) << if (self.multicart) 4 else 5;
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
                const bank: usize = if (self.mode == 1) self.bankHi() else 0;
                return self.rom[self.romOffset(bank, addr)];
            },
            // switchable bank
            0x4000...0x7FFF => {
                const low: usize = if (self.multicart) self.rom_bank & 0x0F else self.rom_bank;
                return self.rom[self.romOffset(self.bankHi() | low, addr)];
            },
            0xA000...0xBFFF => {
                if (!self.ram_enabled or self.ram.len == 0) return 0xFF;
                return self.ram[self.ramOffset(addr)];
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
                if (!self.ram_enabled or self.ram.len == 0) return;
                self.ram[self.ramOffset(addr)] = value;
            },
            else => unreachable,
        }
    }
};

const testing = std.testing;

test "an MBC1M multicart's 2-bit register picks banks 0x10 apart, and the main one only has 4 bits" {
    // every byte of bank N is N, apart from the logo in banks 0 and 0x10
    const rom = try testing.allocator.alloc(u8, 0x100000);
    defer testing.allocator.free(rom);
    for (0..rom.len / RomBankSize) |bank| @memset(rom[bank * RomBankSize ..][0..RomBankSize], @intCast(bank));
    const logo: [0x30]u8 = @splat(0xCE);
    rom[0x0104..0x0134].* = logo;

    var mbc1 = Mbc1.init(rom, &.{});
    try testing.expect(!mbc1.multicart);
    mbc1.write(0x4000, 1); // 0x20 on a plain MBC1
    mbc1.write(0x6000, 1);
    try testing.expectEqual(0x20, mbc1.read(0x0000));

    rom[0x10 * RomBankSize + 0x0104 ..][0..0x30].* = logo;
    var multicart = Mbc1.init(rom, &.{});
    try testing.expect(multicart.multicart);
    multicart.write(0x4000, 1); // the second game
    multicart.write(0x6000, 1);
    try testing.expectEqual(0x10, multicart.read(0x0000));
    multicart.write(0x2000, 0x12); // bit 4 isn't wired up
    try testing.expectEqual(0x12, multicart.read(0x4000));
    multicart.write(0x2000, 0x10); // but it still stops 0 meaning 1
    try testing.expectEqual(0x10, multicart.read(0x4000));
}
