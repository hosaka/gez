const std = @import("std");
const Cart = @import("./cart.zig").Cart;

pub const Mbc = union(enum) {
    None: MbcNone,
    Mbc1: Mbc1,

    pub fn init(cart: *const Cart) Mbc {
        // switch (cart.header.type)
        return Mbc{
            .None = MbcNone.init(cart.rom),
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
            // 8Kb RAM
            0xA000...0xBFFF => {
                return mbc.rom[addr];
            },
            else => {
                unreachable;
            },
        }
    }

    pub fn write(mbc: *MbcNone, addr: u16, value: u8) void {
        switch (addr) {
            // 32Kb ROM
            0x0000...0x7FFF => {
                // read-only
            },
            // 8Kb RAM
            0xA000...0xBFFF => {
                mbc.rom[addr] = value;
            },
            else => {
                unreachable;
            },
        }
    }
};

pub const Mbc1 = struct {
    rom: []u8,

    pub fn init(rom: []u8) Mbc1 {
        return Mbc1{ .rom = rom };
    }

    pub fn read(self: *Mbc1, addr: u16) u8 {
        return self.rom[addr];
    }

    pub fn write(self: *Mbc1, addr: u16, value: u8) void {
        self.rom[addr] = value;
    }
};
