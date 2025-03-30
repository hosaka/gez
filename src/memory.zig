const std = @import("std");
const mbc = @import("./mbc.zig");
const Cart = @import("./cart.zig").Cart;

pub const Mmu = struct {
    // 65,536 bits can be accessed by the 8 bit cpu with a 16 bit bus
    const memsize = 0x10000;

    mem: []u8,
    allocator: std.mem.Allocator,

    mbc: mbc.Mbc,
    rom0: []u8,
    rom1: []u8,
    vram: []u8,
    ram: []u8,
    wram0: []u8,
    wram1: []u8,
    echo: []u8,
    oam: []u8,
    unused: []u8,
    mmio: []u8,
    hram: []u8,

    pub fn init(allocator: std.mem.Allocator, cart: *Cart) !Mmu {
        const block = try allocator.alloc(u8, memsize);
        errdefer allocator.free(block);

        return Mmu{
            .mem = block,
            .mbc = mbc.Mbc.init(cart),
            .allocator = allocator,
            .rom0 = block[0x0000..0x3FFF], // from cart, fixed bank
            .rom1 = block[0x4000..0x7FFF], // from cart, switchable via mapper
            .vram = block[0x8000..0x9FFF],
            .ram = block[0xA000..0xBFFF], // from cart, switchable  if any
            .wram0 = block[0xC000..0xCFFF],
            .wram1 = block[0xD000..0xDFFF],
            .echo = block[0xE000..0xFDFF],
            .oam = block[0xFE00..0xFE9F],
            .unused = block[0xFEA0..0xFEFF],
            .mmio = block[0xFF00..0xFF7F],
            .hram = block[0xFF80..0xFFFE],
        };
    }

    pub fn deinit(self: *Mmu) void {
        self.allocator.free(self.mem);
    }

    pub fn read(self: *Mmu, addr: u16) u8 {
        return switch (addr) {
            // ROM/RAM
            0x0000...0x7FFF, 0xA000...0xBFFF => {
                return self.mbc.read(addr);
            },
            else => {
                return self.mem[addr];
            },
        };
    }

    pub fn write(self: *Mmu, addr: u16, value: u8) void {
        switch (addr) {
            // ROM/RAM
            0x0000...0x7FFF, 0xA000...0xBFFF => {
                self.mbc.write(addr, value);
            },
            else => {
                self.mem[addr] = value;
            },
        }
    }
};
