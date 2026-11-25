const std = @import("std");
const assert = std.debug.assert;

const Cart = @import("./cart.zig").Cart;
const Dma = @import("./dma.zig").Dma;
const Timer = @import("./timer.zig").Timer;

pub const Mmu = struct {
    // 65,536 bits can be accessed by the 8 bit cpu with a 16 bit bus
    const memsize = 0x10000;

    mem: []u8,
    allocator: std.mem.Allocator,

    /// The cartridge slot, the cart sits on the bus at 0000-7FFF and A000-BFFF.
    /// Use `Gameboy.insertCart()/ejectCart()` rather than setting this directly.
    cart: ?*Cart,

    /// DIV, TIMA, TMA and TAC
    timer: Timer,

    /// bytes sent over the serial port
    serial_out: std.ArrayList(u8),
    /// bits of the transfer still to go, 0 if there isn't one
    serial_bits: u4,
    /// the counter bit the serial clock comes from, as of the last M-cycle
    serial_clock: bool,

    /// OAM DMA, it copies into OAM over the bus
    dma: Dma,

    /// what the PPU's using, so the CPU can't
    ppu_locks: PpuLocks,

    /// Bits of IF set this M-cycle that a halted CPU doesn't see till the next
    if_lookahead: u8,

    /// STAT was just written, see `writeIo`
    stat_written: bool,

    /// the row of OAM the OAM scan's reading this M-cycle, null if it isn't
    oam_scan_row: ?u8,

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

    pub fn init(allocator: std.mem.Allocator) !Mmu {
        const block = try allocator.alloc(u8, memsize);
        std.log.debug("allocated {} bytes to MMU", .{block.len});
        errdefer allocator.free(block);

        var mmu = Mmu{
            .mem = block,
            .allocator = allocator,
            .cart = null,
            .timer = .{},
            .dma = .{},
            .ppu_locks = .{},
            .if_lookahead = 0,
            .stat_written = false,
            .oam_scan_row = null,
            .serial_out = .empty,
            .serial_bits = 0,
            .serial_clock = false,
            .rom0 = Region.rom0.slice(block),
            .rom1 = Region.rom1.slice(block),
            .vram = Region.vram.slice(block),
            .ram = Region.cart_ram.slice(block),
            .wram0 = Region.wram0.slice(block),
            .wram1 = Region.wram1.slice(block),
            .echo = Region.echo.slice(block),
            .oam = Region.oam.slice(block),
            .unused = Region.unusable.slice(block),
            .mmio = Region.io.slice(block),
            .hram = Region.hram.slice(block),
            .ie = Region.ie.slice(block),
        };
        mmu.reset();
        return mmu;
    }

    /// Back to the power-on state. The cart, if any, stays in the slot.
    pub fn reset(self: *Mmu) void {
        // memset to zero
        @memset(self.mem, 0);

        // WRAM and HRAM come up random, though here the same each time so runs repeat
        // https://gbdev.io/pandocs/Power_Up_Sequence.html#common-remarks
        var prng: std.Random.DefaultPrng = .init(0x6E7A);
        const random = prng.random();
        random.bytes(self.wram0);
        random.bytes(self.wram1);
        random.bytes(self.hram);

        // map bootrom
        self.mem[IO.BANK] = 0x00;

        // DMA powers on as 0xFF, and so do the object palettes, which the bootrom leaves alone
        // https://gbdev.io/pandocs/Power_Up_Sequence.html#hardware-registers
        self.mem[IO.DMA] = 0xFF;
        self.mem[IO.OBP0] = 0xFF;
        self.mem[IO.OBP1] = 0xFF;

        // the timer's counted an M-cycle by the time the CPU fetches its first instruction
        self.timer = .{ .counter = 4 };
        self.dma = .{};
        self.ppu_locks = .{};
        self.if_lookahead = 0;
        self.stat_written = false;
        self.oam_scan_row = null;
        self.serial_out.clearRetainingCapacity();
        self.serial_bits = 0;
        self.serial_clock = false;
    }

    pub fn deinit(self: *Mmu) void {
        self.serial_out.deinit(self.allocator);
        self.allocator.free(self.mem);
    }

    pub fn read(self: *Mmu, addr: u16) u8 {
        if (self.dma.busConflict(addr)) |byte| return byte;
        return switch (Region.of(addr)) {
            .rom0, .rom1 => {
                // the bootrom sits over the start of the ROM until it unmaps itself
                if (addr < Bootrom.len and self.mem[IO.BANK] == 0x0) {
                    return Bootrom[addr];
                }
                return self.readCart(addr);
            },
            .cart_ram => {
                return self.readCart(addr);
            },
            // while the PPU or DMA are using VRAM and OAM the CPU gets 0xFF
            // https://gbdev.io/pandocs/Accessing_VRAM_and_OAM.html
            .vram, .oam => {
                if (self.blockedForCpu(addr, .read)) return 0xFF;
                return self.mem[addr];
            },
            // Echo RAM, mirror of C000-DDFF
            .echo => {
                return self.mem[addr - 0x2000];
            },
            .io => {
                return self.readIo(addr);
            },
            .wram0, .wram1, .unusable, .hram, .ie => {
                return self.mem[addr];
            },
        };
    }

    pub fn write(self: *Mmu, addr: u16, value: u8) void {
        if (self.dma.busConflict(addr) != null) return; // DMA has the bus
        switch (Region.of(addr)) {
            // ROM/RAM, writes to the ROM area are MBC register writes
            .rom0, .rom1, .cart_ram => {
                if (self.cart) |cart| {
                    cart.write(addr, value);
                }
            },
            // while the PPU or DMA are using VRAM and OAM the writes go nowhere
            .vram, .oam => {
                if (self.blockedForCpu(addr, .write)) return;
                self.mem[addr] = value;
            },
            // Echo RAM, mirror of C000-DDFF
            .echo => {
                self.mem[addr - 0x2000] = value;
            },
            .io => {
                self.writeIo(addr, value);
            },
            .wram0, .wram1, .unusable, .hram, .ie => {
                self.mem[addr] = value;
            },
        }
    }

    /// The PPU locks OAM for the OAM scan, and OAM and VRAM while it draws.
    fn blockedForCpu(self: *const Mmu, addr: u16, comptime access: enum { read, write }) bool {
        const locks = self.ppu_locks;
        return switch (Region.of(addr)) {
            .vram => if (access == .read) locks.vram_read else locks.vram_write,
            .oam => self.dma.isCopying() or (if (access == .read) locks.oam_read else locks.oam_write),
            else => false,
        };
    }

    pub fn tick(self: *Mmu) void {
        self.if_lookahead = 0;
        if (self.timer.tick()) {
            // like the PPU's, a halted CPU only sees it next M-cycle
            self.mem[IO.IF] |= IRQ.TIMER;
            self.if_lookahead |= IRQ.TIMER;
        }
        self.dma.tick(self);

        // The serial clock is bit 8 of the same counter as DIV, so its bits line up with when
        // the console was switched on, not with when the transfer started. Nothing's on the other
        // end, so 1s come in.
        const serial_clock = self.timer.counter & 0x100 != 0;
        if (self.serial_clock and !serial_clock and self.serial_bits > 0) {
            self.mem[IO.SB] = self.mem[IO.SB] << 1 | 1;
            self.serial_bits -= 1;
            if (self.serial_bits == 0) {
                self.mem[IO.SC] &= 0x7F; // done
                self.mem[IO.IF] |= IRQ.SERIAL;
            }
        }
        self.serial_clock = serial_clock;
    }

    /// What OAM DMA reads from `addr`.
    pub fn dmaRead(self: *Mmu, addr: u16) u8 {
        return switch (Region.of(addr)) {
            .rom0, .rom1, .cart_ram => self.readCart(addr),
            .vram, .wram0, .wram1 => self.mem[addr],
            .echo, .oam, .unusable, .io, .hram, .ie => self.mem[addr - 0x2000],
        };
    }

    fn readIo(self: *Mmu, addr: u16) u8 {
        const value = switch (addr) {
            // Joypad, there's no input yet so nothing is ever pressed
            // https://gbdev.io/pandocs/Joypad_Input.html
            // bits 5-4 select buttons/d-pad, 3-0 buttons (0 = pressed)
            IO.P1 => (self.mem[IO.P1] & 0x30) | 0x0F,
            IO.DIV, IO.TIMA, IO.TMA, IO.TAC => self.timer.read(addr),
            else => self.mem[addr],
        };
        return value | IoReadOnes[addr - IO.P1];
    }

    fn writeIo(self: *Mmu, addr: u16, value: u8) void {
        switch (addr) {
            // Joypad, only the two select bits are writable
            IO.P1 => {
                self.mem[IO.P1] = value & 0x30;
            },
            IO.DIV, IO.TIMA, IO.TMA, IO.TAC => {
                self.timer.write(addr, value);
            },
            IO.IF => {
                self.mem[IO.IF] = value & 0x1F;
            },
            // copies XX00-XX9F into OAM, and reads back as what was written
            IO.DMA => {
                self.mem[IO.DMA] = value;
                self.dma.start(value);
            },
            // The CPU can only pick which STAT interrupts it wants (bits 3-6). The mode (bits 0-1)
            // and LY=LYC (bit 2) are what the PPU is doing, so they're left alone. On a DMG the PPU
            // sees all 4 picked at first, which can set off the interrupt (see `Ppu.tick`).
            // https://gbdev.io/pandocs/STAT.html#spurious-stat-interrupts
            IO.STAT => {
                self.mem[IO.STAT] = (self.mem[IO.STAT] & 0x07) | (value & 0x78);
                self.stat_written = true;
            },
            // LY is the line the PPU is on, it's read-only
            IO.LY => {},
            // only the power switch (bit 7) is writable, bits 0-3 say which channels are playing,
            // and switching off stops them all
            // https://gbdev.io/pandocs/Audio_Registers.html#ff26--nr52-audio-master-control
            IO.NR52 => {
                const playing = if (value & 0x80 != 0) self.mem[IO.NR52] & 0x0F else 0;
                self.mem[IO.NR52] = (value & 0x80) | playing;
            },
            // Triggering a channel starts it playing if its DAC's on, and turning the DAC off stops
            // it. Its length timer can stop it too, but there's no APU to run it yet.
            // https://gbdev.io/pandocs/Audio_details.html#dacs
            IO.NR14, IO.NR24, IO.NR34, IO.NR44 => {
                self.mem[addr] = value;
                const channel = soundChannel(addr);
                if (value & 0x80 != 0 and self.mem[IO.NR52] & 0x80 != 0 and self.dacOn(channel)) {
                    self.mem[IO.NR52] |= @as(u8, 1) << channel;
                }
            },
            IO.NR12, IO.NR22, IO.NR30, IO.NR42 => {
                self.mem[addr] = value;
                const channel = soundChannel(addr);
                if (!self.dacOn(channel)) self.mem[IO.NR52] &= ~(@as(u8, 1) << channel);
            },
            // Serial transfer with no link cable, so whatever's sent is just collected. With the
            // internal clock the 8 bits go at 8192 Hz, see `tick`.
            // https://gbdev.io/pandocs/Serial_Data_Transfer_(Link_Cable).html
            IO.SC => {
                self.mem[IO.SC] = value;
                if (value & 0x81 == 0x81) {
                    self.serial_out.append(self.allocator, self.mem[IO.SB]) catch {}; // dropping output is fine
                    self.serial_bits = 8;
                }
            },
            // Unmap bootrom
            IO.BANK => {
                self.mem[IO.BANK] = 0x1;
            },
            else => {
                self.mem[addr] = value;
            },
        }
    }

    /// Channels 1-4 as 0-3, from one of their registers. They're 5 apart, from NR10.
    fn soundChannel(addr: u16) u2 {
        return @intCast((addr - IO.NR10) / 5);
    }

    /// Whether a channel's DAC is on: channel 3 has a switch, the others are on unless their
    /// volume and envelope direction are all 0
    fn dacOn(self: *const Mmu, channel: u2) bool {
        if (channel == 2) return self.mem[IO.NR30] & 0x80 != 0;
        const nrx2 = IO.NR12 + @as(u16, channel) * 5;
        return self.mem[nrx2] & 0xF8 != 0;
    }

    /// On a DMG the CPU getting at OAM while the PPU's scanning it garbles the row the PPU's
    /// reading, and that includes the 16-bit inc/dec unit working on an address there. A row's 4
    /// 16-bit words and it's all bitwise, so it's done a byte of each word at a time.
    /// https://gbdev.io/pandocs/OAM_Corruption_Bug.html
    pub fn corruptOam(self: *Mmu, access: OamAccess) void {
        const row = self.oam_scan_row orelse return;
        if (row == 0) return; // the first 2 objects are safe
        const oam = self.oam;
        if (access == .read_incrementing and row >= 4 and row < 19) {
            // the row before gets a mix of its neighbours' first words, and is copied over both
            for (0..2) |byte| {
                const a = oam[(row - 2) * 8 + byte];
                const b = oam[(row - 1) * 8 + byte];
                const c = oam[row * 8 + byte];
                const d = oam[(row - 1) * 8 + 4 + byte];
                oam[(row - 1) * 8 + byte] = (b & (a | c | d)) | (a & c & d);
            }
            @memcpy(oam[row * 8 ..][0..8], oam[(row - 1) * 8 ..][0..8]);
            @memcpy(oam[(row - 2) * 8 ..][0..8], oam[(row - 1) * 8 ..][0..8]);
        }
        // its first word's mixed with the row before's first and third, and the rest are copied
        const this = oam[@as(usize, row) * 8 ..][0..8];
        const before = oam[(@as(usize, row) - 1) * 8 ..][0..8];
        for (0..2) |byte| {
            const a = this[byte];
            const b = before[byte];
            const c = before[4 + byte];
            this[byte] = if (access == .write) ((a ^ c) & (b ^ c)) ^ c else b | (a & c);
        }
        @memcpy(this[2..], before[2..]);
    }

    fn readCart(self: *Mmu, addr: u16) u8 {
        // with nothing in the slot the data lines are pulled high
        const cart = self.cart orelse return 0xFF;
        return cart.read(addr);
    }
};

/// The bits of FF00-FF7F that always read as 1.
/// Bits that don't exist, write-only bits, and whole registers that aren't there on a DMG.
/// https://gbdev.io/pandocs/Hardware_Reg_List.html
/// https://gbdev.io/pandocs/Audio_Registers.html
const IoReadOnes: [0x80]u8 = ones: {
    var ones: [0x80]u8 = @splat(0xFF); // nothing there
    const registers = [_]struct { u16, u8 }{
        .{ IO.P1, 0xC0 },
        .{ IO.SB, 0x00 },
        .{ IO.SC, 0x7E },
        .{ IO.DIV, 0x00 },
        .{ IO.TIMA, 0x00 },
        .{ IO.TMA, 0x00 },
        .{ IO.TAC, 0xF8 },
        .{ IO.IF, 0xE0 },
        // sound: the length timers, periods and trigger bits are write-only
        .{ IO.NR10, 0x80 },
        .{ IO.NR11, 0x3F },
        .{ IO.NR12, 0x00 },
        .{ IO.NR13, 0xFF },
        .{ IO.NR14, 0xBF },
        .{ IO.NR21, 0x3F },
        .{ IO.NR22, 0x00 },
        .{ IO.NR23, 0xFF },
        .{ IO.NR24, 0xBF },
        .{ IO.NR30, 0x7F },
        .{ IO.NR31, 0xFF },
        .{ IO.NR32, 0x9F },
        .{ IO.NR33, 0xFF },
        .{ IO.NR34, 0xBF },
        .{ IO.NR41, 0xFF },
        .{ IO.NR42, 0x00 },
        .{ IO.NR43, 0x00 },
        .{ IO.NR44, 0xBF },
        .{ IO.NR50, 0x00 },
        .{ IO.NR51, 0x00 },
        .{ IO.NR52, 0x70 },
        .{ IO.LCDC, 0x00 },
        .{ IO.STAT, 0x80 },
        .{ IO.SCY, 0x00 },
        .{ IO.SCX, 0x00 },
        .{ IO.LY, 0x00 },
        .{ IO.LYC, 0x00 },
        .{ IO.DMA, 0x00 },
        .{ IO.BGP, 0x00 },
        .{ IO.OBP0, 0x00 },
        .{ IO.OBP1, 0x00 },
        .{ IO.WY, 0x00 },
        .{ IO.WX, 0x00 },
    };
    for (registers) |register| {
        const addr, const mask = register;
        ones[addr - IO.P1] = mask;
    }
    @memset(ones[0x30..0x40], 0x00); // wave RAM, FF30-FF3F
    break :ones ones;
};

/// Where everything is on the CPU's bus
pub const Region = enum {
    rom0,
    rom1,
    vram,
    cart_ram,
    wram0,
    wram1,
    echo,
    oam,
    unusable,
    io,
    hram,
    ie,

    /// First and last address
    /// https://gbdev.io/pandocs/Memory_Map.html
    pub fn range(self: Region) struct { u16, u16 } {
        return switch (self) {
            .rom0 => .{ 0x0000, 0x3FFF }, // 16 KiB ROM (from cart, fixed bank)
            .rom1 => .{ 0x4000, 0x7FFF }, // 16 KiB ROM (from cart, switchable via mapper)
            .vram => .{ 0x8000, 0x9FFF }, // 8 KiB Video RAM
            .cart_ram => .{ 0xA000, 0xBFFF }, // 8 KiB External RAM (from cart, switchable if any)
            .wram0 => .{ 0xC000, 0xCFFF }, // 4 KiB Work RAM
            .wram1 => .{ 0xD000, 0xDFFF }, // 4 KiB Work RAM
            .echo => .{ 0xE000, 0xFDFF }, // Echo RAM (mirror of C000-DDFF)
            .oam => .{ 0xFE00, 0xFE9F }, // Object Attribute Memory (OAM)
            .unusable => .{ 0xFEA0, 0xFEFF }, // Not Usable
            .io => .{ 0xFF00, 0xFF7F }, // IO Registers
            .hram => .{ 0xFF80, 0xFFFE }, // High RAM (HRAM)
            .ie => .{ 0xFFFF, 0xFFFF }, // Interrupt Enable register (IE)
        };
    }

    pub fn of(addr: u16) Region {
        // regions are in address order with no gaps
        inline for (comptime std.enums.values(Region)) |region| {
            const last = comptime region.range()[1];
            if (addr <= last) return region;
        }
        unreachable;
    }

    /// The region's bytes in `mem`, the whole 64 KiB the CPU can see
    pub fn slice(self: Region, mem: []u8) []u8 {
        const first, const last = self.range();
        return mem[first .. @as(usize, last) + 1];
    }
};

// The regions follow on from each other, with no gaps or overlaps, and cover the whole bus
comptime {
    var next: usize = 0;
    for (std.enums.values(Region)) |region| {
        const first, const last = region.range();
        assert(first == next and last >= first);
        next = @as(usize, last) + 1;
    }
    assert(next == 0x10000);
}

/// How the CPU gets at OAM, for the OAM bug
pub const OamAccess = enum { read, write, read_incrementing };

/// What locks the PPU imposes on the CPU. Reads are locked a little earlier than writes.
/// https://gbdev.io/pandocs/Accessing_VRAM_and_OAM.html
pub const PpuLocks = struct {
    oam_read: bool = false,
    oam_write: bool = false,
    vram_read: bool = false,
    vram_write: bool = false,
};

pub const IRQ = struct {
    pub const JOYPAD = 1 << 4;
    pub const SERIAL = 1 << 3;
    pub const TIMER = 1 << 2;
    pub const LCD = 1 << 1;
    pub const VBLANK = 1 << 0;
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
    /// Set to non-zero to disable boot ROM
    pub const BANK = 0xFF50;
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

const Bootrom = [_]u8{
    0x31, 0xFE, 0xFF, 0xAF, 0x21, 0xFF, 0x9F, 0x32, 0xCB, 0x7C, 0x20, 0xFB, 0x21, 0x26, 0xFF, 0x0E,
    0x11, 0x3E, 0x80, 0x32, 0xE2, 0x0C, 0x3E, 0xF3, 0xE2, 0x32, 0x3E, 0x77, 0x77, 0x3E, 0xFC, 0xE0,
    0x47, 0x11, 0x04, 0x01, 0x21, 0x10, 0x80, 0x1A, 0xCD, 0x95, 0x00, 0xCD, 0x96, 0x00, 0x13, 0x7B,
    0xFE, 0x34, 0x20, 0xF3, 0x11, 0xD8, 0x00, 0x06, 0x08, 0x1A, 0x13, 0x22, 0x23, 0x05, 0x20, 0xF9,
    0x3E, 0x19, 0xEA, 0x10, 0x99, 0x21, 0x2F, 0x99, 0x0E, 0x0C, 0x3D, 0x28, 0x08, 0x32, 0x0D, 0x20,
    0xF9, 0x2E, 0x0F, 0x18, 0xF3, 0x67, 0x3E, 0x64, 0x57, 0xE0, 0x42, 0x3E, 0x91, 0xE0, 0x40, 0x04,
    0x1E, 0x02, 0x0E, 0x0C, 0xF0, 0x44, 0xFE, 0x90, 0x20, 0xFA, 0x0D, 0x20, 0xF7, 0x1D, 0x20, 0xF2,
    0x0E, 0x13, 0x24, 0x7C, 0x1E, 0x83, 0xFE, 0x62, 0x28, 0x06, 0x1E, 0xC1, 0xFE, 0x64, 0x20, 0x06,
    0x7B, 0xE2, 0x0C, 0x3E, 0x87, 0xE2, 0xF0, 0x42, 0x90, 0xE0, 0x42, 0x15, 0x20, 0xD2, 0x05, 0x20,
    0x4F, 0x16, 0x20, 0x18, 0xCB, 0x4F, 0x06, 0x04, 0xC5, 0xCB, 0x11, 0x17, 0xC1, 0xCB, 0x11, 0x17,
    0x05, 0x20, 0xF5, 0x22, 0x23, 0x22, 0x23, 0xC9,
    // logo bitmap
    0xCE, 0xED, 0x66, 0x66, 0xCC, 0x0D, 0x00, 0x0B,
    0x03, 0x73, 0x00, 0x83, 0x00, 0x0C, 0x00, 0x0D, 0x00, 0x08, 0x11, 0x1F, 0x88, 0x89, 0x00, 0x0E,
    0xDC, 0xCC, 0x6E, 0xE6, 0xDD, 0xDD, 0xD9, 0x99, 0xBB, 0xBB, 0x67, 0x63, 0x6E, 0x0E, 0xEC, 0xCC,
    0xDD, 0xDC, 0x99, 0x9F, 0xBB, 0xB9, 0x33, 0x3E,
    // checksum
    0x3C, 0x42, 0xB9, 0xA5, 0xB9, 0xA5, 0x42, 0x3C,
    0x21, 0x04, 0x01, 0x11, 0xA8, 0x00, 0x1A, 0x13, 0xBE, 0x20, 0xFE, 0x23, 0x7D, 0xFE, 0x34, 0x20,
    0xF5, 0x06, 0x19, 0x78, 0x86, 0x23, 0x05, 0x20, 0xFB, 0x86, 0x20, 0xFE, 0x3E, 0x01, 0xE0, 0x50,
};

comptime {
    assert(Bootrom.len == 256);
}

const testing = std.testing;

test "the CPU can't change STAT's mode or LY, they belong to the PPU" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    mmu.mem[IO.STAT] = 0x01; // VBlank
    mmu.mem[IO.LY] = 144;

    mmu.write(IO.STAT, 0x40); // turn on the LY=LYC interrupt, with 0 in the mode bits
    mmu.write(IO.LY, 0);

    try testing.expectEqual(0xC1, mmu.read(IO.STAT)); // still VBlank, bit 7 reads 1
    try testing.expectEqual(144, mmu.read(IO.LY));
}

test "the CPU can't get at OAM or VRAM while the PPU has them locked" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    const vram = 0x8000;
    const oam = 0xFE00;
    mmu.write(vram, 0x11); // both are free
    mmu.write(oam, 0x22);

    mmu.ppu_locks = .{ .oam_read = true }; // OAM reads get locked first
    try testing.expectEqual(0xFF, mmu.read(oam));
    mmu.write(oam, 0x33);
    mmu.ppu_locks = .{ .oam_read = true, .oam_write = true, .vram_read = true, .vram_write = true };
    try testing.expectEqual(0xFF, mmu.read(vram));
    mmu.write(vram, 0x44);
    mmu.write(oam, 0x55);

    mmu.ppu_locks = .{};
    try testing.expectEqual(0x11, mmu.read(vram));
    try testing.expectEqual(0x33, mmu.read(oam)); // only the write while it was all locked went nowhere
}

test "addresses land in the right region, right up to the edges" {
    try testing.expectEqual(.rom0, Region.of(0x0000));
    try testing.expectEqual(.rom1, Region.of(0x7FFF));
    try testing.expectEqual(.vram, Region.of(0x8000));
    try testing.expectEqual(.echo, Region.of(0xFDFF));
    try testing.expectEqual(.oam, Region.of(0xFE9F));
    try testing.expectEqual(.unusable, Region.of(0xFEA0));
    try testing.expectEqual(.io, Region.of(0xFF7F));
    try testing.expectEqual(.ie, Region.of(0xFFFF));
}

test "DMA powers on as 0xFF" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    try testing.expectEqual(0xFF, mmu.read(IO.DMA));
}

test "bits that don't exist or are write-only read as 1" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();

    const cases = [_]struct { u16, u8 }{
        .{ IO.SC, 0x7E },
        .{ IO.TAC, 0xF8 },
        .{ IO.IF, 0xE0 },
        .{ IO.NR13, 0xFF }, // write-only
        .{ IO.NR52, 0x70 },
        .{ 0xFF03, 0xFF }, // nothing there
        .{ IO.BANK, 0xFF }, // only the bootrom sees it
        .{ IO.VBK, 0xFF }, // CGB only
    };
    for (cases) |case| {
        const addr, const ones = case;
        mmu.write(addr, 0x00);
        try testing.expectEqual(ones, mmu.read(addr));
    }

    // NR52's channel bits can't be written, all of IE can
    mmu.write(IO.NR52, 0xFF);
    try testing.expectEqual(0xF0, mmu.read(IO.NR52));
    mmu.write(IO.IE, 0xFF);
    try testing.expectEqual(0xFF, mmu.read(IO.IE));
}

test "NR52 says which channels are playing: triggered with their DAC on, until it's turned off" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    mmu.write(IO.NR52, 0x80); // sound on
    mmu.write(IO.NR12, 0xF3); // channel 1's DAC on
    mmu.write(IO.NR14, 0x87); // trigger
    mmu.write(IO.NR24, 0x80); // channel 2's DAC is off, so it doesn't start
    try testing.expectEqual(0xF1, mmu.read(IO.NR52));

    mmu.write(IO.NR12, 0x00); // DAC off
    try testing.expectEqual(0xF0, mmu.read(IO.NR52));
    mmu.write(IO.NR12, 0xF3);
    mmu.write(IO.NR14, 0x80);
    mmu.write(IO.NR52, 0x00); // sound off stops everything
    try testing.expectEqual(0x70, mmu.read(IO.NR52));
}

test "a serial transfer takes 8 ticks of the 8192 Hz clock, which runs off DIV's counter" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    mmu.timer.counter = 0x01F0; // the clock's next tick is 4 M-cycles away
    mmu.write(IO.SB, 0x42);
    mmu.write(IO.SC, 0x81);

    for (0..4 + 7 * 128 - 1) |_| mmu.tick();
    try testing.expect(mmu.read(IO.SC) & 0x80 != 0); // still going
    mmu.tick();
    try testing.expectEqual(0x7F, mmu.read(IO.SC)); // done, with the unused bits reading 1
    try testing.expect(mmu.mem[IO.IF] & IRQ.SERIAL != 0);
    try testing.expectEqual(0xFF, mmu.read(IO.SB)); // nothing on the other end
    try testing.expectEqualSlices(u8, &.{0x42}, mmu.serial_out.items);
}

test "the OAM bug garbles the row the OAM scan's reading, from the row before it" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    for (mmu.oam, 0..) |*byte, i| byte.* = @intCast(i);

    mmu.corruptOam(.write); // not scanning, nothing happens
    try testing.expectEqual(0x10, mmu.oam[0x10]);

    mmu.oam_scan_row = 2;
    mmu.corruptOam(.write);
    // the first word's ((a ^ c) & (b ^ c)) ^ c of itself and the row before's first and third
    try testing.expectEqual(((0x10 ^ 0x0C) & (0x08 ^ 0x0C)) ^ 0x0C, mmu.oam[0x10]);
    try testing.expectEqualSlices(u8, mmu.oam[0x0A..0x10], mmu.oam[0x12..0x18]); // the rest's copied

    mmu.oam_scan_row = 0;
    const first_row = mmu.oam[0..8].*;
    mmu.corruptOam(.read);
    try testing.expectEqualSlices(u8, &first_row, mmu.oam[0..8]); // the first 2 objects are safe
}
