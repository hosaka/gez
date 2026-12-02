//! The CPU's bus: what's at each address, and the timer, APU, DMA and serial port on it.

const std = @import("std");
const assert = std.debug.assert;

const Apu = @import("./apu.zig").Apu;
const Cart = @import("./cart.zig").Cart;
const Dma = @import("./dma.zig").Dma;
const Joypad = @import("./joypad.zig").Joypad;
const Serial = @import("./serial.zig").Serial;
const Timer = @import("./timer.zig").Timer;

pub const Mmu = @This();

// 65,536 bytes can be accessed by the 8 bit cpu with a 16 bit bus
const AddressSpaceSize = 0x10000;

/// How far echo RAM is from the WRAM it mirrors
const EchoOffset = Region.echo.range()[0] - Region.wram0.range()[0];

/// The cartridge slot, the cart sits on the bus at 0000-7FFF and A000-BFFF.
/// Use `Gameboy.insertCart()/ejectCart()` rather than setting this directly.
cart: ?*Cart,

/// DIV, TIMA, TMA and TAC
timer: Timer,

/// NR10-NR52 and wave RAM, the APU goes by the timer's counter too
apu: Apu,

/// P1, and the buttons the frontend says are held
joypad: Joypad,

/// SB and SC, and what's been sent over them
serial: Serial,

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

/// the full 64 KiB of memory available to the MMU
mem: []u8,
allocator: std.mem.Allocator,

/// the regions of `mem` that are used as a whole
wram0: []u8,
wram1: []u8,
oam: []u8,
hram: []u8,

pub fn init(allocator: std.mem.Allocator) !Mmu {
    const block = try allocator.alloc(u8, AddressSpaceSize);
    std.log.debug("allocated {} bytes to MMU", .{block.len});
    errdefer allocator.free(block);

    var mmu = Mmu{
        .cart = null,
        .timer = .{},
        .apu = .{},
        .joypad = .{},
        .dma = .{},
        .ppu_locks = .{},
        .if_lookahead = 0,
        .stat_written = false,
        .oam_scan_row = null,
        .serial = .{},
        .mem = block,
        .allocator = allocator,
        .wram0 = Region.wram0.slice(block),
        .wram1 = Region.wram1.slice(block),
        .oam = Region.oam.slice(block),
        .hram = Region.hram.slice(block),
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
    self.apu.reset();
    self.joypad = .{};
    self.dma = .{};
    self.ppu_locks = .{};
    self.if_lookahead = 0;
    self.stat_written = false;
    self.oam_scan_row = null;
    self.serial.reset();
}

pub fn deinit(self: *Mmu) void {
    self.serial.deinit(self.allocator);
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
            return self.mem[addr - EchoOffset];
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
            self.mem[addr - EchoOffset] = value;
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
        self.mem[IO.IF] |= Interrupt.timer.bit();
        self.if_lookahead |= Interrupt.timer.bit();
    }
    self.apu.tick(self.timer.counter);
    self.dma.tick(self);
    if (self.serial.tick(self.timer.counter)) self.mem[IO.IF] |= Interrupt.serial.bit();
    if (self.cart) |cart| cart.tick();
}

/// What the frontend says is held down. Pressing a button in a selected row requests the interrupt.
pub fn setButtons(self: *Mmu, held: std.EnumSet(Joypad.Button)) void {
    if (self.joypad.setHeld(held)) self.mem[IO.IF] |= Interrupt.joypad.bit();
}

/// What OAM DMA reads from `addr`.
pub fn dmaRead(self: *Mmu, addr: u16) u8 {
    return switch (Region.of(addr)) {
        .rom0, .rom1, .cart_ram => self.readCart(addr),
        .vram, .wram0, .wram1 => self.mem[addr],
        .echo, .oam, .unusable, .io, .hram, .ie => self.mem[addr - EchoOffset],
    };
}

fn readIo(self: *Mmu, addr: u16) u8 {
    const value = switch (addr) {
        IO.P1 => self.joypad.read(),
        IO.SB, IO.SC => self.serial.read(addr),
        IO.DIV, IO.TIMA, IO.TMA, IO.TAC => self.timer.read(addr),
        IO.NR10...IO.WAVE_RAM_END => self.apu.read(addr),
        else => self.mem[addr],
    };
    const io_start, _ = Region.io.range();
    return value | IoReadOnes[addr - io_start];
}

fn writeIo(self: *Mmu, addr: u16, value: u8) void {
    switch (addr) {
        // only the two select bits can be written, and selecting a row with a button held in it
        // requests the interrupt
        IO.P1 => if (self.joypad.write(value)) {
            self.mem[IO.IF] |= Interrupt.joypad.bit();
        },
        IO.DIV, IO.TIMA, IO.TMA, IO.TAC => {
            self.timer.write(addr, value);
            // resetting DIV can make a falling edge for DIV-APU too
            self.apu.clockDiv(self.timer.counter);
        },
        IO.IF => {
            self.mem[IO.IF] = value & Interrupt.all;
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
        IO.NR10...IO.WAVE_RAM_END => {
            self.apu.write(addr, value);
        },
        IO.SB, IO.SC => {
            self.serial.write(self.allocator, addr, value);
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

/// The bits of FF00-FF7F that always read as 1.
/// Bits that don't exist, write-only bits, and whole registers that aren't there on a DMG.
/// https://gbdev.io/pandocs/Hardware_Reg_List.html
/// https://gbdev.io/pandocs/Audio_Registers.html
const IoReadOnes: [Region.io.size()]u8 = ones: {
    const io_start, _ = Region.io.range();
    var ones: [Region.io.size()]u8 = @splat(0xFF); // nothing there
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
        ones[addr - io_start] = mask;
    }
    @memset(ones[IO.WAVE_RAM - io_start .. IO.WAVE_RAM_END - io_start + 1], 0x00);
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

    pub fn size(self: Region) usize {
        const first, const last = self.range();
        return @as(usize, last) - first + 1;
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
    assert(next == AddressSpaceSize);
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

/// The 5 interrupts, by their bit in IE and IF. The lower the bit the sooner it's handled.
/// https://gbdev.io/pandocs/Interrupts.html
pub const Interrupt = enum(u3) {
    vblank,
    lcd,
    timer,
    serial,
    joypad,

    /// All 5 bits, IF's top 3 aren't there
    pub const all: u8 = bits: {
        var bits: u8 = 0;
        for (std.enums.values(Interrupt)) |interrupt| bits |= interrupt.bit();
        break :bits bits;
    };

    /// Its bit in IE and IF
    pub fn bit(self: Interrupt) u8 {
        return @as(u8, 1) << @backingInt(self);
    }

    /// Where the CPU calls its handler
    pub fn vector(self: Interrupt) u16 {
        return switch (self) {
            .vblank => 0x0040,
            .lcd => 0x0048,
            .timer => 0x0050,
            .serial => 0x0058,
            .joypad => 0x0060,
        };
    }

    /// The one handled first of those `pending` (IE & IF), null for none
    pub fn of(pending: u8) ?Interrupt {
        const bits = pending & all;
        if (bits == 0) return null;
        const first: Interrupt = @fromBackingInt(@as(u3, @intCast(@ctz(bits))));
        return first;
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
    pub const WAVE_RAM = 0xFF30;
    pub const WAVE_RAM_END = 0xFF3F;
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
    try testing.expect(mmu.mem[IO.IF] & Interrupt.serial.bit() != 0);
    try testing.expectEqual(0xFF, mmu.read(IO.SB)); // nothing on the other end
    try testing.expectEqualSlices(u8, &.{0x42}, mmu.serial.out.items);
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

test "a button pressed in a selected row shows in P1 and requests the joypad interrupt" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    mmu.write(IO.IF, 0);
    mmu.write(IO.P1, 0x10); // the buttons row

    mmu.setButtons(.initOne(.start));
    try testing.expectEqual(0xD7, mmu.read(IO.P1)); // start is bit 3
    try testing.expectEqual(Interrupt.joypad.bit(), mmu.read(IO.IF) & Interrupt.joypad.bit());
}

test "of the pending interrupts the lowest bit's handled first, IF's top 3 bits aren't any" {
    try testing.expectEqual(0x1F, Interrupt.all);
    try testing.expectEqual(null, Interrupt.of(0x00));
    try testing.expectEqual(null, Interrupt.of(0xE0));
    try testing.expectEqual(.timer, Interrupt.of(Interrupt.joypad.bit() | Interrupt.timer.bit()));
    try testing.expectEqual(0x0060, Interrupt.joypad.vector());
}
