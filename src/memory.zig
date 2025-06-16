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
    ie: []u8,

    pub fn init(allocator: std.mem.Allocator, cart: *const Cart) !Mmu {
        const block = try allocator.alloc(u8, memsize);
        std.debug.print("Allocated {} bytes to MMU\n", .{block.len});
        errdefer allocator.free(block);

        return Mmu{
            .mem = block,
            .mbc = mbc.Mbc.init(cart),
            .allocator = allocator,
            .rom0 = block[0x0000..0x3FFF], // 16 KiB ROM (from cart, fixed bank)
            .rom1 = block[0x4000..0x7FFF], // 16 KiB ROM (from cart, switchable via mapper)
            .vram = block[0x8000..0x9FFF], // 8 KiB Video RAM
            .ram = block[0xA000..0xBFFF], // 8 KiB External RAM (from cart, switchable if any)
            .wram0 = block[0xC000..0xCFFF], // 4 KiB Work RAM
            .wram1 = block[0xD000..0xDFFF], // 4 KiB Work RAM
            .echo = block[0xE000..0xFDFF], // Echo RAM (mirror of C000..DDFF)
            .oam = block[0xFE00..0xFE9F], // Object Attribute Memory (OAM)
            .unused = block[0xFEA0..0xFEFF], // Not Usable
            .mmio = block[0xFF00..0xFF7F], // IO Registers
            .hram = block[0xFF80..0xFFFE], // High RAM (HRAM)
            .ie = block[0xFFFF..0xFFFF], // Interrupt Enable register (IE)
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
            // VRAM
            0x8000...0x9FFF => {
                const mode: u2 = @truncate(self.mem[IO.STAT]);
                switch (mode) {
                    0, 1, 2 => {
                        self.mem[addr] = value;
                    },
                    3 => {},
                }
            },
            else => {
                self.mem[addr] = value;
            },
        }
    }
};

pub const IO = struct {
    /// Joypad
    pub const P1 = 0xFF00;
    /// Joypad
    pub const JOYP = P1;
    /// Serial transfer data
    pub const SB = 0xFF01;
    /// Serial transfer control
    pub const SC = 0xFF02;
    /// Divider register
    pub const DIV = 0xFF04;
    /// Timer counter
    pub const TIMA = 0xFF05;
    /// Timer modulo
    pub const TMA = 0xFF06;
    /// Timer control
    pub const TAC = 0xFF07;
    /// Interrupt flag
    pub const IF = 0xFF0F;
    /// Channel 1 sweep
    pub const NR10 = 0xFF10;
    /// Channel 1 length timer & duty cycle
    pub const NR11 = 0xFF11;
    pub const NR12 = 0xFF12;
    pub const NR13 = 0xFF13;
    pub const NR14 = 0xFF14;
    pub const NR21 = 0xFF16;
    pub const NR22 = 0xFF17;
    pub const NR23 = 0xFF18;
    pub const NR24 = 0xFF19;
    pub const NR30 = 0xFF1A;
    pub const NR31 = 0xFF1B;
    pub const NR32 = 0xFF1C;
    pub const NR33 = 0xFF1D;
    pub const NR34 = 0xFF1E;
    pub const NR41 = 0xFF20;
    pub const NR42 = 0xFF21;
    pub const NR43 = 0xFF22;
    pub const NR44 = 0xFF23;
    pub const NR50 = 0xFF24;
    pub const NR51 = 0xFF25;
    pub const NR52 = 0xFF26;
    pub const LCDC = 0xFF40;
    /// LCD status register
    pub const STAT = 0xFF41;
    pub const SCY = 0xFF42;
    pub const SCX = 0xFF43;
    pub const LY = 0xFF44;
    pub const LYC = 0xFF45;
    pub const DMA = 0xFF46;
    pub const BGP = 0xFF47;
    pub const OBP0 = 0xFF48;
    pub const OBP1 = 0xFF49;
    pub const WY = 0xFF4A;
    pub const WX = 0xFF4B;
    pub const KEY1 = 0xFF4D;
    pub const VBK = 0xFF4F;
    pub const HDMA1 = 0xFF51;
    pub const HDMA2 = 0xFF52;
    pub const HDMA3 = 0xFF53;
    pub const HDMA4 = 0xFF54;
    pub const HDMA5 = 0xFF55;
    pub const RP = 0xFF56;
    pub const BCPS = 0xFF68;
    pub const BCPD = 0xFF69;
    pub const OCPS = 0xFF6A;
    pub const OCPD = 0xFF6B;
    pub const SVBK = 0xFF70;
    pub const IE = 0xFFFF;
};
