const std = @import("std");
const testing = std.testing;
const assert = std.debug.assert;

const Mmu = @import("./memory.zig").Mmu;
const IO = @import("./memory.zig").IO;
const Instruction = @import("./instructions.zig").Instruction;
const InstructionNames = @import("./instructions.zig").InstructionNames;
const CBInstructionNames = @import("./instructions.zig").CBInstructionNames;
const Instructions = @import("./instructions.zig").Instructions;

pub const Reg = enum(u8) { AF, DE, BC, HL, SP, PC, A, F, B, C, D, E, H, L };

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

    pub fn read(self: *Registers, reg: Reg) u16 {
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

    pub fn write(self: *Registers, reg: Reg, value: u16) void {
        return switch (reg) {
            .AF => self.af.full = value,
            .BC => self.bc.full = value,
            .DE => self.de.full = value,
            .HL => self.hl.full = value,
            .SP => self.sp = value,
            .PC => self.pc = value,
            .A => self.af.half.hi = @truncate(value),
            .F => self.af.half.lo = @truncate(value),
            .B => self.bc.half.hi = @truncate(value),
            .C => self.bc.half.lo = @truncate(value),
            .D => self.de.half.hi = @truncate(value),
            .E => self.de.half.lo = @truncate(value),
            .H => self.hl.half.hi = @truncate(value),
            .L => self.hl.half.lo = @truncate(value),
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

test "ALU" {}

pub const Cpu = @This();

reg: Registers,
mmu: *Mmu,
ticks: usize,
ticker: usize,
ime: bool, // interrupt master enable
halt: bool,

pub fn init(mmu: *Mmu) !Cpu {
    return Cpu{
        .reg = Registers.init(),
        .mmu = mmu,
        .ticks = 0,
        .ticker = 0,
        .ime = false,
        .halt = false,
    };
}

pub fn tick(self: *Cpu) usize {
    // todo: check interrupts

    // fetch
    const opcode: u8 = self.read8(self.reg.pc);
    // if (opcode == 0xCB) {
    //     const cb_opcode: u8 = self.mmu.read(self.reg.pc + 1);
    //     std.debug.print("PC 0x{X:0>4} 0x{X:0>2} {s}\n", .{ self.reg.pc, opcode, CBInstructionNames[cb_opcode] });
    // } else {
    //     std.debug.print("PC 0x{X:0>4} 0x{X:0>2} {s}\n", .{ self.reg.pc, opcode, InstructionNames[opcode] });
    // }
    self.reg.pc +%= 1;

    // decode
    const instruction: Instruction = Instructions[opcode];

    // execute
    instruction(self);

    const t = self.ticks;
    self.ticker += t;
    self.ticks = 0;
    return t;
}

pub fn read8(self: *Cpu, address: u16) u8 {
    self.ticks += 4;
    return self.mmu.read(address);
}

pub fn write8(self: *Cpu, address: u16, value: u8) void {
    self.ticks += 4;
    self.mmu.write(address, value);
}

pub fn read16(self: *Cpu, address: u16) u16 {
    return @intCast(@as(u16, self.read8(address)) | @as(u16, self.read8(address + 1)) << 8);
}

pub fn write16(self: *Cpu, address: u16, value: u16) void {
    self.write8(address, @truncate(value));
    self.write8(address + 1, @intCast(value >> 8));
}

pub fn cycle(self: *Cpu) void {
    self.ticks += 4;
}

pub fn dump(self: *Cpu) void {
    std.debug.print(
        \\ SP {x}
    , .{self.reg.sp});
}

/// Setup registers and MMIO, if not using bootrom.
pub fn setup(self: *Cpu) void {
    self.cpu.reg.write(.AF, 0x01B0);
    self.cpu.reg.write(.BC, 0x0013);
    self.cpu.reg.write(.DE, 0x00D8);
    self.cpu.reg.write(.HL, 0x014D);
    self.cpu.reg.write(.PC, 0x0100);
    self.cpu.reg.write(.SP, 0xFFFE);

    self.mmu.mem[IO.P1] = 0xCF;
    self.mmu.mem[IO.SB] = 0x00;
    self.mmu.mem[IO.SC] = 0x7E;
    self.mmu.mem[IO.DIV] = 0xAB;
    self.mmu.mem[IO.TIMA] = 0x00;
    self.mmu.mem[IO.TMA] = 0x00;
    self.mmu.mem[IO.TAC] = 0xF8;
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
    // self.mmu.mem[IO.OBP0] = 0xFF;
    // self.mmu.mem[IO.OBP1] = 0xFF;
    self.mmu.mem[IO.WY] = 0x00;
    self.mmu.mem[IO.WX] = 0x00;
    self.mmu.mem[IO.IE] = 0x00;
}
