const std = @import("std");
const testing = std.testing;
const assert = std.debug.assert;

const Cart = @import("./cart.zig").Cart;
const Mmu = @import("./memory.zig").Mmu;
const Ppu = @import("./ppu.zig").Ppu;
const IO = @import("./memory.zig").IO;
const IRQ = @import("./memory.zig").IRQ;
const OamAccess = @import("./memory.zig").OamAccess;
const Instruction = @import("./instructions.zig").Instruction;
const InstructionNames = @import("./instructions.zig").InstructionNames;
const CBInstructionNames = @import("./instructions.zig").CBInstructionNames;
const Instructions = @import("./instructions.zig").Instructions;

pub const Reg = enum(u8) {
    AF,
    DE,
    BC,
    HL,
    SP,
    PC,
    A,
    F,
    B,
    C,
    D,
    E,
    H,
    L,

    /// The integer type of a register: u16 for the pairs and SP/PC,
    /// u8 for the single registers. Used so 8-bit math can't silently
    /// happen in 16 bits.
    pub fn Int(comptime self: Reg) type {
        return switch (self) {
            .AF, .BC, .DE, .HL, .SP, .PC => u16,
            .A, .F, .B, .C, .D, .E, .H, .L => u8,
        };
    }
};

pub const Register = packed union {
    full: u16,

    // todo: handle endianness with @import("builtin").target.cpu.arch.endian()
    half: packed struct {
        lo: u8,
        hi: u8,
    },

    pub fn init(value: u16) Register {
        return Register{
            .full = value,
        };
    }
};

pub const Registers = struct {
    af: Register, // accumulator & flags
    bc: Register,
    de: Register,
    hl: Register,

    sp: u16, // stack pointer
    pc: u16, // program counter

    pub fn init() Registers {
        return Registers{
            .af = Register.init(0x00),
            .bc = Register.init(0x00),
            .de = Register.init(0x00),
            .hl = Register.init(0x00),
            .sp = 0x00,
            .pc = 0x00,
        };
    }

    pub fn read(self: *const Registers, comptime reg: Reg) reg.Int() {
        return switch (reg) {
            .AF => self.af.full,
            .BC => self.bc.full,
            .DE => self.de.full,
            .HL => self.hl.full,
            .SP => self.sp,
            .PC => self.pc,
            .A => self.af.half.hi,
            .F => self.af.half.lo,
            .B => self.bc.half.hi,
            .C => self.bc.half.lo,
            .D => self.de.half.hi,
            .E => self.de.half.lo,
            .H => self.hl.half.hi,
            .L => self.hl.half.lo,
        };
    }

    pub fn write(self: *Registers, comptime reg: Reg, value: reg.Int()) void {
        return switch (reg) {
            .AF => self.af.full = value,
            .BC => self.bc.full = value,
            .DE => self.de.full = value,
            .HL => self.hl.full = value,
            .SP => self.sp = value,
            .PC => self.pc = value,
            .A => self.af.half.hi = value,
            .F => self.af.half.lo = value,
            .B => self.bc.half.hi = value,
            .C => self.bc.half.lo = value,
            .D => self.de.half.hi = value,
            .E => self.de.half.lo = value,
            .H => self.hl.half.hi = value,
            .L => self.hl.half.lo = value,
        };
    }
};

test "Register endianness" {
    const reg = Register.init(0xFF11);
    try testing.expectEqual(@as(u16, 0xFF11), reg.full);
    try testing.expectEqual(@as(u8, 0xFF), reg.half.hi);
    try testing.expectEqual(@as(u8, 0x11), reg.half.lo);
}

test "Register flags" {
    // const reg = Register.init(0x00);
}

test "Registers read/write" {
    const af = .AF;
    const a = .A;
    const f = .F;
    var regs = Registers.init();
    try testing.expectEqual(0x00, regs.read(af));
    regs.write(af, 0xFF11);
    try testing.expectEqual(0xFF11, regs.read(af));
    try testing.expectEqual(0xFF, regs.read(a));
    try testing.expectEqual(0x11, regs.read(f));
    regs.write(a, 0x11);
    try testing.expectEqual(0x11, regs.read(a));
    regs.write(f, 0xFF);
    try testing.expectEqual(0xFF, regs.read(f));
}

test "Registers have the right width" {
    var regs = Registers.init();
    try testing.expectEqual(u8, @TypeOf(regs.read(.A)));
    try testing.expectEqual(u8, @TypeOf(regs.read(.L)));
    try testing.expectEqual(u16, @TypeOf(regs.read(.HL)));
    try testing.expectEqual(u16, @TypeOf(regs.read(.SP)));

    // the pair and its halves are the same storage
    regs.write(.HL, 0x12FF);
    regs.write(.L, regs.read(.L) +% 1);
    try testing.expectEqual(0x1200, regs.read(.HL));
}

test "ALU" {}

/// A ROM-only cart with `code` at the entry point 0x0100
fn testRom(code: []const u8) [0x8000]u8 {
    var rom: [0x8000]u8 = @splat(0);
    @memcpy(rom[0x0100..][0..code.len], code);
    return rom;
}

test "HALT waits for an interrupt, even with IME off" {
    var rom = testRom(&.{ 0x76, 0x3C }); // halt; inc a
    var cart = try Cart.init(testing.allocator, &rom);
    defer cart.deinit();
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    mmu.cart = &cart;
    var cpu = try Cpu.init(&mmu);
    cpu.setup();
    cpu.reg.write(.A, 0);
    mmu.write(IO.IE, IRQ.TIMER);
    mmu.write(IO.IF, 0);

    _ = cpu.tick(); // halt
    try testing.expect(cpu.halt);
    try testing.expectEqual(4, cpu.tick()); // still halted
    try testing.expectEqual(0x0101, cpu.reg.pc);

    mmu.write(IO.IF, IRQ.TIMER);
    _ = cpu.tick(); // wakes up, IME is off so no handler, it just runs the next instruction
    try testing.expect(!cpu.halt);
    try testing.expectEqual(1, cpu.reg.read(.A));
    try testing.expectEqual(0x0102, cpu.reg.pc);
}

test "HALT bug: byte after HALT is read twice" {
    var rom = testRom(&.{ 0x76, 0x3C, 0x00 }); // halt; inc a; nop
    var cart = try Cart.init(testing.allocator, &rom);
    defer cart.deinit();
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    mmu.cart = &cart;
    var cpu = try Cpu.init(&mmu);
    cpu.setup();
    cpu.reg.write(.A, 0);
    // interrupt already pending, with IME off
    mmu.write(IO.IE, IRQ.VBLANK);
    mmu.write(IO.IF, IRQ.VBLANK);

    _ = cpu.tick(); // halt
    _ = cpu.tick(); // its second M-cycle sees the interrupt, so it's inc a, and PC doesn't move
    try testing.expect(!cpu.halt);
    try testing.expectEqual(0x0101, cpu.reg.pc);
    _ = cpu.tick(); // inc a, again
    try testing.expectEqual(2, cpu.reg.read(.A));
    try testing.expectEqual(0x0102, cpu.reg.pc);
}

test "HALT bug: EI right before HALT returns to the HALT" {
    var rom = testRom(&.{ 0xFB, 0x76, 0x00 }); // ei; halt; nop
    var cart = try Cart.init(testing.allocator, &rom);
    defer cart.deinit();
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    mmu.cart = &cart;
    var cpu = try Cpu.init(&mmu);
    cpu.setup();
    mmu.write(IO.IE, IRQ.VBLANK);
    mmu.write(IO.IF, IRQ.VBLANK);

    _ = cpu.tick(); // ei
    try testing.expect(!cpu.ime); // not yet...
    _ = cpu.tick(); // halt
    try testing.expect(cpu.ime); // ...but now
    try testing.expectEqual(20, cpu.tick()); // vblank interrupt
    try testing.expectEqual(0x0040, cpu.reg.pc);
    const return_address = @as(u16, mmu.read(cpu.reg.sp)) | @as(u16, mmu.read(cpu.reg.sp + 1)) << 8;
    try testing.expectEqual(0x0101, return_address); // the HALT, not the byte after it
}

pub const Cpu = @This();

reg: Registers,
mmu: *Mmu,
ticks: usize,
ticker: usize,
ime: bool, // interrupt master enable
ime_scheduled: bool, // EI only enables IME after the next instruction
halt: bool,
halt_started: ?bool, // HALT has just run, with IME as it was then
halt_bug: bool,
breakpoint: bool, // set when the CPU runs `LD B,B` (test ROMs and debuggers use it as a breakpoint)
ppu: ?*Ppu, // the hardware runs off the same clock, null for CPU only tests

pub fn init(mmu: *Mmu) !Cpu {
    return Cpu{
        .reg = Registers.init(),
        .mmu = mmu,
        .ticks = 0,
        .ticker = 0,
        .ime = false,
        .ime_scheduled = false,
        .halt = false,
        .halt_started = null,
        .halt_bug = false,
        .breakpoint = false,
        .ppu = null,
    };
}

pub fn tick(self: *Cpu) usize {
    self.step();
    const t = self.ticks;
    self.ticker += t;
    self.ticks = 0;
    return t;
}

fn step(self: *Cpu) void {
    // was there an EI right before this instruction?
    const enable_ime = self.ime_scheduled;

    // fetch
    const opcode: u8 = self.read8(self.reg.pc);
    const pending = self.pendingInterrupts();

    // HALT keeps doing this fetch and throwing it away until an interrupt is pending, and it sees
    // them half an M-cycle later than a running CPU
    if (self.halt) {
        if (self.halt_started) |ime| {
            // This fetch is HALT's second M-cycle, and it only stops if there's no interrupt yet,
            // as a running CPU sees them. The "HALT bug": with IME off it doesn't, and PC isn't
            // incremented, so the byte after the HALT is read twice. e.g. `halt; inc a`
            // increments A twice, and an `rst` straight after returns to the `rst` itself.
            self.halt_started = null;
            if (pending == 0) return;
            self.halt = false;
            if (!ime) self.halt_bug = true;
        } else {
            if (pending & ~self.mmu.if_lookahead == 0) return;
            self.halt = false;
        }
    }

    if (self.ime and pending != 0) {
        self.serviceInterrupt();
        return;
    }
    // if (opcode == 0xCB) {
    //     const cb_opcode: u8 = self.mmu.read(self.reg.pc + 1);
    //     std.debug.print("PC 0x{X:0>4} 0x{X:0>2} {s}\n", .{ self.reg.pc, opcode, CBInstructionNames[cb_opcode] });
    // } else {
    //     std.debug.print("PC 0x{X:0>4} 0x{X:0>2} {s}\n", .{ self.reg.pc, opcode, InstructionNames[opcode] });
    // }
    if (self.halt_bug) {
        self.halt_bug = false;
    } else {
        self.reg.pc +%= 1;
    }

    if (opcode == 0x40) self.breakpoint = true; // LD B,B

    // decode
    const instruction: Instruction = Instructions[opcode];

    // execute
    instruction(self);

    // a DI straight after EI cancels it
    if (enable_ime and self.ime_scheduled) {
        self.ime = true;
        self.ime_scheduled = false;
    }
}

/// https://gbdev.io/pandocs/Interrupts.html
pub fn pendingInterrupts(self: *Cpu) u8 {
    return self.mmu.read(IO.IF) & self.mmu.read(IO.IE) & 0x1F;
}

/// https://gbdev.io/pandocs/Interrupts.html#interrupt-handling
fn serviceInterrupt(self: *Cpu) void {
    self.ime = false;

    // HALT bug with EI right before the HALT the handler returns to the HALT itself
    if (self.halt_bug) {
        self.halt_bug = false;
        self.reg.pc -%= 1;
    }

    self.cycle();
    self.oamBug(self.reg.sp, .write);
    self.reg.sp -%= 1;
    self.write8(self.reg.sp, @intCast(self.reg.pc >> 8));
    // Which interrupt it is is only worked out now, so if that push went to IE it can be a
    // different one, or none at all and it's off to 0x0000 instead, leaving IF alone
    const pending = self.pendingInterrupts();
    self.reg.sp -%= 1;
    self.write8(self.reg.sp, @truncate(self.reg.pc));
    if (pending == 0) {
        self.reg.pc = 0x0000;
    } else {
        // lowest bit has the highest priority: VBlank, LCD, Timer, Serial, Joypad
        const bit: u3 = @intCast(@ctz(pending));
        self.mmu.write(IO.IF, self.mmu.read(IO.IF) & ~(@as(u8, 1) << bit));
        self.reg.pc = 0x0040 + @as(u16, bit) * 8;
    }
    self.cycle();
    assert(self.ticks == 20);
}

pub fn read8(self: *Cpu, address: u16) u8 {
    self.cycle();
    self.oamBug(address, .read);
    return self.mmu.read(address);
}

pub fn write8(self: *Cpu, address: u16, value: u8) void {
    self.cycle();
    self.oamBug(address, .write);
    self.mmu.write(address, value);
}

/// A read while the 16-bit inc/dec unit works on the same address, as `ld a, [hl+]` does
pub fn readIncrementing(self: *Cpu, address: u16) u8 {
    self.cycle();
    self.oamBug(address, .read_incrementing);
    return self.mmu.read(address);
}

/// The 16-bit inc/dec unit puts what it's working on out on the address bus, so it sets off the
/// OAM bug like a write would.
/// https://gbdev.io/pandocs/OAM_Corruption_Bug.html#accurate-description
pub fn oamBug(self: *Cpu, address: u16, access: OamAccess) void {
    if (address >= 0xFE00 and address <= 0xFEFF) self.mmu.corruptOam(access);
}

pub fn read16(self: *Cpu, address: u16) u16 {
    return @as(u16, self.read8(address)) | @as(u16, self.read8(address +% 1)) << 8;
}

pub fn write16(self: *Cpu, address: u16, value: u16) void {
    self.write8(address, @truncate(value));
    self.write8(address +% 1, @intCast(value >> 8));
}

/// 3 M-cycles: SP goes down, then it goes down again as each byte's written
pub fn push16(self: *Cpu, value: u16) void {
    self.cycle();
    self.oamBug(self.reg.sp, .write);
    self.reg.sp -%= 1;
    self.write8(self.reg.sp, @intCast(value >> 8));
    self.reg.sp -%= 1;
    self.write8(self.reg.sp, @truncate(value));
}

/// 2 M-cycles, SP going up as the first byte's read
pub fn pop16(self: *Cpu) u16 {
    const lo = self.readIncrementing(self.reg.sp);
    self.reg.sp +%= 1;
    const hi = self.read8(self.reg.sp);
    self.reg.sp +%= 1;
    return @as(u16, hi) << 8 | lo;
}

pub fn cycle(self: *Cpu) void {
    self.mmu.tick(); // timer, DMA
    if (self.ppu) |ppu| ppu.tick(4);
    self.ticks += 4;
}

pub fn dump(self: *Cpu) void {
    std.debug.print(
        \\ SP {x}
    , .{self.reg.sp});
}

/// Setup registers and MMIO, if not using bootrom.
/// https://gbdev.io/pandocs/Power_Up_Sequence.html#cpu-registers
pub fn setup(self: *Cpu) void {
    self.reg.write(.AF, 0x01B0);
    self.reg.write(.BC, 0x0013);
    self.reg.write(.DE, 0x00D8);
    self.reg.write(.HL, 0x014D);
    self.reg.write(.PC, 0x0100);
    self.reg.write(.SP, 0xFFFE);

    // the bootrom unmaps itself as its very last instruction
    self.mmu.mem[IO.BANK] = 0x01;

    self.mmu.mem[IO.P1] = 0xCF;
    self.mmu.mem[IO.SB] = 0x00;
    self.mmu.mem[IO.SC] = 0x7E;
    self.mmu.timer = .{ .counter = 0xABC8, .tima = 0x00, .tma = 0x00, .tac = 0xF8 }; // DIV is the counter's top byte
    self.mmu.mem[IO.IF] = 0xE1;
    self.mmu.mem[IO.NR10] = 0x80;
    self.mmu.mem[IO.NR11] = 0xBF;
    self.mmu.mem[IO.NR12] = 0xF3;
    self.mmu.mem[IO.NR13] = 0xFF;
    self.mmu.mem[IO.NR14] = 0xBF;
    self.mmu.mem[IO.NR21] = 0x3F;
    self.mmu.mem[IO.NR22] = 0x00;
    self.mmu.mem[IO.NR23] = 0xFF;
    self.mmu.mem[IO.NR24] = 0xBF;
    self.mmu.mem[IO.NR30] = 0x7F;
    self.mmu.mem[IO.NR31] = 0xFF;
    self.mmu.mem[IO.NR32] = 0x9F;
    self.mmu.mem[IO.NR33] = 0xFF;
    self.mmu.mem[IO.NR34] = 0xBF;
    self.mmu.mem[IO.NR41] = 0xFF;
    self.mmu.mem[IO.NR42] = 0x00;
    self.mmu.mem[IO.NR43] = 0x00;
    self.mmu.mem[IO.NR44] = 0xBF;
    self.mmu.mem[IO.NR50] = 0x77;
    self.mmu.mem[IO.NR51] = 0xF3;
    self.mmu.mem[IO.NR52] = 0xF1;
    self.mmu.mem[IO.LCDC] = 0x91;
    self.mmu.mem[IO.STAT] = 0x85;
    self.mmu.mem[IO.SCY] = 0x00;
    self.mmu.mem[IO.SCX] = 0x00;
    self.mmu.mem[IO.LY] = 0x00;
    self.mmu.mem[IO.LYC] = 0x00;
    self.mmu.mem[IO.DMA] = 0xFF;
    self.mmu.mem[IO.BGP] = 0xFC;
    self.mmu.mem[IO.OBP0] = 0xFF;
    self.mmu.mem[IO.OBP1] = 0xFF;
    self.mmu.mem[IO.WY] = 0x00;
    self.mmu.mem[IO.WX] = 0x00;
    self.mmu.mem[IO.IE] = 0x00;
}
