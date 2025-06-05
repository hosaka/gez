const std = @import("std");
const testing = std.testing;
const assert = std.debug.assert;

const memory = @import("./memory.zig");

pub const clock_speed = 4194304; // 4.194304Mhz

pub const Reg = enum(u8) { AF, DE, BC, HL, SP, PC, A, F, B, C, D, E, H, L };

// need to use @enumToInt to get these to work with bitwise ops
// pub const Flag = enum(u8) { FlagZ = 0x80, FlagN = 0x40, FlagH = 0x20, FlagC = 0x10 };

pub const FlagZ: u8 = 0x80;
pub const FlagN: u8 = 0x40;
pub const FlagH: u8 = 0x20;
pub const FlagC: u8 = 0x10;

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

    sp: u16,
    pc: u16,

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

    // pub fn lo(self: *Register) u8 {
    //     return @intCast(self.value & 0x00FF);
    // }
    //
    // pub fn setLo(self: *Register, value: u8) void {
    //     self.value = (self.value & 0xFF00) | value;
    //     self.masked();
    // }
    //
    // pub fn hi(self: *Register) u8 {
    //     return @intCast(self.value >> 8);
    // }
    //
    // pub fn setHi(self: *Register, value: u8) void {
    //     self.value = (@as(u16, value) << 8) | (@as(u16, value) & 0x00FF);
    // }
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

pub const Cpu = struct {
    // general purpose registers
    reg: Registers,
    mmu: *memory.Mmu,
    ticks: usize,
    ticker: usize,

    pub fn init(mmu: *memory.Mmu) !Cpu {
        return Cpu{
            .reg = Registers.init(),
            .mmu = mmu,
            .ticks = 0,
            .ticker = 0,
        };
    }

    pub fn tick(self: *Cpu) usize {
        // todo: check interrupts

        // fetch
        std.debug.print("Tick PC 0x{X} SP 0x{X}\n", .{ self.reg.pc, self.reg.sp });
        const opcode: u8 = self.read8(self.reg.pc);
        std.debug.print("    OP 0x{X}\n", .{opcode});
        self.reg.pc +%= 1;

        // decode
        const instruction: Instruction = Instructions[opcode];

        // execute
        // const cycles = self.execute(instruction);
        instruction(self);

        const t = self.ticks;
        self.ticker += t;
        self.ticks = 0;
        return t;
    }

    fn read8(self: *Cpu, address: u16) u8 {
        self.ticks += 4;
        return self.mmu.read(address);
    }

    fn write8(self: *Cpu, address: u16, value: u8) void {
        self.ticks += 4;
        self.mmu.write(address, value);
    }

    fn read16(self: *Cpu, address: u16) u16 {
        return @intCast(@as(u16, self.read8(address)) | @as(u16, self.read8(address + 1)) << 8);
    }

    fn write16(self: *Cpu, address: u16, value: u16) void {
        self.write8(address, @truncate(value));
        self.write8(address + 1, @intCast(value >> 8));
    }

    fn cycle(self: *Cpu) void {
        self.ticks += 4;
    }

    fn execute(self: *Cpu, instruction: Instruction) void {
        instruction(self);
    }

    fn dump(self: *Cpu) void {
        std.debug.print(
            \\ SP {x}
        , .{self.reg.sp});
    }
};

const Instruction = *const fn (cpu: *Cpu) void;

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#NOP
fn nop(cpu: *Cpu) void {
    // do nothing
    assert(cpu.ticks == 4);
}

// no closures in zig, but we can generate anon struct and return a function
// see https://github.com/ziglang/zig/blob/master/lib/std/hash_map.zig

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#LD_r16,n16
fn ld16(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            cpu.reg.write(reg, cpu.read16(cpu.reg.pc));
            cpu.reg.pc +%= 2;
            assert(cpu.ticks == 12);
        }
    }.exec;
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#LD__n16_,A
fn ldXa(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            cpu.write8(cpu.reg.read(reg), @truncate(cpu.reg.read(.A)));
            assert(cpu.ticks == 8);
        }
    }.exec;
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#INC_r16
fn inc16(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const old = cpu.reg.read(reg);
            const new = old +% 1;
            cpu.reg.write(reg, new);
            cpu.cycle();
            assert(cpu.ticks == 8);
        }
    }.exec;
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#INC_r8
fn inc8(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const old = cpu.reg.read(reg);
            const new = old +% 1;
            cpu.reg.write(reg, new);

            var flags = cpu.reg.read(.F);
            flags &= ~(FlagZ | FlagN | FlagH);
            if (new & 0x0F == 0) {
                flags |= FlagH;
            }
            if (new == 0) {
                flags |= FlagZ;
            }
            cpu.reg.write(.F, flags);

            assert(cpu.ticks == 4);
        }
    }.exec;
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#DEC_r8
fn dec8(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const old = cpu.reg.read(reg);
            const new = old -% 1;
            cpu.reg.write(reg, new);

            var flags = cpu.reg.read(.F);
            flags &= ~(FlagZ | FlagH);
            if (new & 0x0F == 0) {
                flags |= FlagH;
            }
            if (new == 0) {
                flags |= FlagZ;
            }
            cpu.reg.write(.F, flags);

            assert(cpu.ticks == 4);
        }
    }.exec;
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#LD_r8,n8
fn ld8(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            cpu.reg.write(reg, cpu.read8(cpu.reg.pc));
            cpu.reg.pc +%= 1;
            assert(cpu.ticks == 8);
        }
    }.exec;
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#RLCA
fn rlca(cpu: *Cpu) void {
    const old = cpu.reg.read(.A);
    const carry = old & 0x80;
    const new = (old << 1) | carry;
    cpu.reg.write(.A, new);
    cpu.reg.write(.F, 0);
    if (carry != 0) {
        cpu.reg.write(.F, FlagC);
    }
    assert(cpu.ticks == 4);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#LD__n16_,SP
fn lda16sp(cpu: *Cpu) void {
    const address = cpu.read16(cpu.reg.pc);
    cpu.reg.pc +%= 2;
    cpu.write16(address, cpu.reg.sp);
    assert(cpu.ticks == 20);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#ADD_HL,r16
fn adhl(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            cpu.cycle();
            const old = cpu.reg.read(.HL);
            const val = cpu.reg.read(reg);
            // const new = old +% val;
            // wider int to easily handle overflow checks
            const new = @as(u32, @intCast(old)) + @as(u32, @intCast(val));
            cpu.reg.write(.HL, @intCast(new));

            var flags = cpu.reg.read(.F);
            flags &= ~(FlagZ | FlagN | FlagH);

            // half-carry, overflow from bit 11
            if ((new & 0x1000) != 0) {
                flags |= FlagH;
            }
            // full-carry, overflow from bit 15
            if ((new & 0x10000) != 0) {
                flags |= FlagC;
            }
            cpu.reg.write(.F, flags);

            assert(cpu.ticks == 8);
        }
    }.exec;
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#LD_A,_r16_
fn ldaX(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            cpu.reg.write(.A, cpu.read8(cpu.reg.read(reg)));
            assert(cpu.ticks == 8);
        }
    }.exec;
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#INC_r16
fn dec16(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const old = cpu.reg.read(reg);
            const new = old -% 1;
            cpu.reg.write(reg, new);
            cpu.cycle();
            assert(cpu.ticks == 8);
        }
    }.exec;
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#RRCA
fn rrca(cpu: *Cpu) void {
    const old = cpu.reg.read(.A);
    const carry = old & 1;
    const new = (old >> 1) | (carry << 7);
    cpu.reg.write(.A, new);
    cpu.reg.write(.F, 0);
    if (carry != 0) {
        cpu.reg.write(.F, FlagC);
    }
    assert(cpu.ticks == 4);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#STOP
fn stop(cpu: *Cpu) void {
    assert(cpu.ticks == 4);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#RLA
fn rla(cpu: *Cpu) void {
    const old = cpu.reg.read(.A);
    const carry = old & 0x80;
    const new = (old << 1) | carry;
    const flag = cpu.reg.read(.F) & FlagC != 0;
    cpu.reg.write(.A, new);
    cpu.reg.write(.F, 0);
    if (flag) {
        cpu.reg.write(.F, FlagC);
    }
    assert(cpu.ticks == 4);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#JR_n16
fn jr(cpu: *Cpu) void {
    const offset = cpu.read8(cpu.reg.pc);
    cpu.reg.pc +%= 1;
    cpu.cycle();
    const offset_signed: i8 = @bitCast(offset);
    cpu.reg.pc = @intCast(@as(i16, @intCast(cpu.reg.pc)) + @as(i16, @intCast(offset_signed)));
    assert(cpu.ticks == 12);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#RRA
fn rra(cpu: *Cpu) void {
    const old = cpu.reg.read(.A);
    const carry = old & 1;
    const new = (old >> 1) | (carry << 7);
    const flag = cpu.reg.read(.F) & FlagC != 0;
    cpu.reg.write(.A, new);
    cpu.reg.write(.F, 0);
    if (flag) {
        cpu.reg.write(.F, FlagC);
    }
    assert(cpu.ticks == 4);
}

fn is_flag(cpu: *Cpu, comptime flag: u8, comptime invert: bool) bool {
    const val = (cpu.reg.read(.F) & flag) != 0;
    return if (invert) !val else val;
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#JR_cc,n16
fn jr_cc(comptime flag: u8, comptime invert: bool) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const offset = cpu.read8(cpu.reg.pc);
            cpu.reg.pc +%= 1;
            if (is_flag(cpu, flag, invert)) {
                cpu.cycle();
                const offset_signed: i8 = @bitCast(offset);
                cpu.reg.pc = @intCast(@as(i16, @intCast(cpu.reg.pc)) + @as(i16, @intCast(offset_signed)));
                assert(cpu.ticks == 12);
            } else {
                assert(cpu.ticks == 8);
            }
        }
    }.exec;
}

const jrnz = jr_cc(FlagZ, false);
const jrnc = jr_cc(FlagC, false);
const jrz = jr_cc(FlagZ, true);
const jrc = jr_cc(FlagC, true);

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#LD__HLI_,A
fn ldhlia(cpu: *Cpu) void {
    const hl = cpu.reg.read(.HL);
    cpu.write8(hl, @truncate(cpu.reg.read(.A)));
    cpu.reg.write(.HL, hl +% 1);
    assert(cpu.ticks == 8);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#LD_A,_HLI_
fn ldahli(cpu: *Cpu) void {
    const hl = cpu.reg.read(.HL);
    cpu.reg.write(.A, cpu.read8(hl));
    cpu.reg.write(.HL, hl +% 1);
    assert(cpu.ticks == 8);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#LD__HLD_,A
fn ldhlda(cpu: *Cpu) void {
    const hl = cpu.reg.read(.HL);
    cpu.write8(hl, @truncate(cpu.reg.read(.A)));
    cpu.reg.write(.HL, hl -% 1);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#INC__HL_
fn inchl(cpu: *Cpu) void {
    const hl = cpu.reg.read(.HL);
    const val = cpu.read8(hl) +% 1;
    cpu.write8(hl, val);

    var flags = cpu.reg.read(.F);
    flags &= ~(FlagZ | FlagN | FlagH);
    if (val & 0x0F == 0) {
        flags |= FlagH;
    }
    if (val == 0) {
        flags |= FlagZ;
    }
    cpu.reg.write(.F, flags);
    assert(cpu.ticks == 12);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#DEC__HL_
fn dechl(cpu: *Cpu) void {
    const hl = cpu.reg.read(.HL);
    const val = cpu.read8(hl) -% 1;
    cpu.write8(hl, val);

    var flags = cpu.reg.read(.F);
    flags &= ~(FlagZ | FlagH);
    flags |= FlagN;
    if (val & 0x0F == 0x0F) {
        flags |= FlagH;
    }
    if (val == 0) {
        flags |= FlagZ;
    }
    cpu.reg.write(.F, flags);
    assert(cpu.ticks == 12);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#LD__HL_,n8
fn ldhl8(cpu: *Cpu) void {
    const hl = cpu.reg.read(.HL);
    const val = cpu.read8(cpu.reg.pc);
    cpu.reg.pc +%= 1;
    cpu.write8(hl, val);
    assert(cpu.ticks == 12);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#LD_A,_HLD_
fn ldahld(cpu: *Cpu) void {
    const hl = cpu.reg.read(.HL);
    const val = cpu.read8(hl);
    cpu.reg.write(.A, val);
    cpu.reg.write(.HL, hl -% 1);
    assert(cpu.ticks == 8);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#LD_r8,r8
fn ld(comptime dst: Reg, comptime src: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            if (dst != src) {
                const val = cpu.reg.read(src);
                cpu.reg.write(dst, val);
            }
            assert(cpu.ticks == 4);
        }
    }.exec;
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#LD_r8,_HL_
fn ldXhl(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const hl = cpu.reg.read(.HL);
            const val = cpu.read8(hl);
            cpu.reg.write(reg, val);
            assert(cpu.ticks == 8);
        }
    }.exec;
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#LD__HL_,r8
fn ldhlX(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const hl = cpu.reg.read(.HL);
            const val = cpu.reg.read(reg);
            cpu.write8(hl, @truncate(val));
            assert(cpu.ticks == 8);
        }
    }.exec;
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#HALT
fn halt(cpu: *Cpu) void {
    // todo: test IME flag
    _ = cpu;
}

fn adda(cpu: *Cpu, val: u8) void {
    const old = cpu.reg.read(.A);
    const new = @as(u32, @intCast(old)) + @as(u32, @intCast(val));
    cpu.reg.write(.A, @intCast(new));

    var flags = cpu.reg.read(.F);
    if (new == 0) {
        flags |= FlagZ;
    }
    // half-carry, overflow from bit 3
    if ((new & 0x10) != 0) {
        flags |= FlagH;
    }
    // full-carry, overflow from bit 7
    if ((new & 0x100) != 0) {
        flags |= FlagC;
    }
    cpu.reg.write(.F, flags);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#ADD_A,n8
fn adda8(cpu: *Cpu) void {
    const val = cpu.read8(cpu.reg.pc);
    cpu.reg.pc +%= 1;
    adda(cpu, val);
    assert(cpu.ticks == 8);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#ADC_A,r8
fn add(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const val = cpu.reg.read(reg);
            adda(cpu, @truncate(val));
            assert(cpu.ticks == 4);
        }
    }.exec;
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#ADD_A,_HL_
fn addhl(cpu: *Cpu) void {
    const hl = cpu.reg.read(.HL);
    const val = cpu.read8(hl);
    adda(cpu, @truncate(val));
    assert(cpu.ticks == 8);
}

fn adca(cpu: *Cpu, val: u8) void {
    const old = cpu.reg.read(.A);

    var flags = cpu.reg.read(.F);
    const carry = @intFromBool((flags & FlagC) != 0);
    const new = @as(u32, @intCast(old)) + @as(u32, @intCast(val)) + @as(u32, @intCast(carry));

    cpu.reg.write(.A, @intCast(new));
    if (new == 0) {
        flags |= FlagZ;
    }
    if ((new & 0x10) != 0) {
        flags |= FlagH;
    }
    if ((new & 0x100) != 0) {
        flags |= FlagC;
    }
    cpu.reg.write(.F, flags);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#ADC_A,n8
fn adca8(cpu: *Cpu) void {
    const val = cpu.read8(cpu.reg.pc);
    cpu.reg.pc +%= 1;
    adca(cpu, val);
    assert(cpu.ticks == 8);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#ADC_A,r8
fn adc(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const val = cpu.reg.read(reg);
            adca(cpu, @truncate(val));
            assert(cpu.ticks == 4);
        }
    }.exec;
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#ADC_A,_HL_
fn adchl(cpu: *Cpu) void {
    const hl = cpu.reg.read(.HL);
    const val = cpu.read8(hl);
    adca(cpu, @truncate(val));
    assert(cpu.ticks == 8);
}

fn suba(cpu: *Cpu, val: u8) void {
    const old = cpu.reg.read(.A);
    const new = @as(u32, @intCast(old)) - @as(u32, @intCast(val));
    cpu.reg.write(.A, @intCast(new));

    var flags = cpu.reg.read(.F);
    if (old == val) {
        flags |= FlagZ;
    }
    if ((new & 0x0F) < (val & 0x0F)) {
        flags |= FlagH;
    }
    if ((new & 0x100) != 0) {
        flags |= FlagC;
    }
    cpu.reg.write(.F, flags);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#SUB_A,n8
fn suba8(cpu: *Cpu) void {
    const val = cpu.read8(cpu.reg.pc);
    cpu.reg.pc +%= 1;
    suba(cpu, val);
    assert(cpu.ticks == 8);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#SUB_A,r8
fn sub(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const val = cpu.reg.read(reg);
            suba(cpu, @truncate(val));
            assert(cpu.ticks == 4);
        }
    }.exec;
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#SUB_A,_HL_
fn subhl(cpu: *Cpu) void {
    const hl = cpu.reg.read(.HL);
    const val = cpu.read8(hl);
    suba(cpu, val);
    assert(cpu.ticks == 8);
}

fn sbca(cpu: *Cpu, val: u8) void {
    const old = cpu.reg.read(.A);
    var flags = cpu.reg.read(.F);

    const carry = @intFromBool((flags & FlagC) != 0);
    const new = @as(u32, @intCast(old)) - @as(u32, @intCast(val)) - @as(u32, @intCast(carry));
    cpu.reg.write(.A, @intCast(new));

    flags = FlagN;
    if (new == 0) {
        flags |= FlagZ;
    }
    if ((old & 0x0F) < ((val & 0x0F) + carry)) {
        flags |= FlagH;
    }
    if ((new & 0x100) != 0) {
        flags |= FlagC;
    }
    cpu.reg.write(.F, flags);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#SBC_A,n8
fn sbca8(cpu: *Cpu) void {
    const val = cpu.read8(cpu.reg.pc);
    cpu.reg.pc +%= 1;
    sbca(cpu, val);
    assert(cpu.ticks == 8);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#SBC_A,r8
fn sbc(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const val = cpu.reg.read(reg);
            sbca(cpu, @truncate(val));
            assert(cpu.ticks == 4);
        }
    }.exec;
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#SBC_A,_HL_
fn sbchl(cpu: *Cpu) void {
    const hl = cpu.reg.read(.HL);
    const val = cpu.read8(hl);
    sbca(cpu, val);
    assert(cpu.ticks == 8);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#AND_A,n8
fn anda(cpu: *Cpu, val: u8) void {
    const old = cpu.reg.read(.A);
    const new = old & val;
    cpu.reg.write(.A, new);
    cpu.reg.write(.F, FlagH | if (new == 0) FlagZ else 0);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#AND_A,r8
fn and_(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const val = cpu.reg.read(reg);
            anda(cpu, @truncate(val));
            assert(cpu.ticks == 4);
        }
    }.exec;
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#AND_A,_HL_
fn andhl(cpu: *Cpu) void {
    const hl = cpu.reg.read(.HL);
    const val = cpu.read8(hl);
    anda(cpu, val);
    assert(cpu.ticks == 8);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#XOR_A,n8
fn xora(cpu: *Cpu, val: u8) void {
    const old = cpu.reg.read(.A);
    const new = old ^ val;
    cpu.reg.write(.A, new);
    cpu.reg.write(.F, if (new == 0) FlagZ else 0);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#XOR_A,r8
fn xor_(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const val = cpu.reg.read(reg);
            xora(cpu, @truncate(val));
            assert(cpu.ticks == 4);
        }
    }.exec;
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#XOR_A,_HL_
fn xorhl(cpu: *Cpu) void {
    const hl = cpu.reg.read(.HL);
    const val = cpu.read8(hl);
    xora(cpu, val);
    assert(cpu.ticks == 8);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#OR_A,n8
fn ora(cpu: *Cpu, val: u8) void {
    const old = cpu.reg.read(.A);
    const new = old | val;
    cpu.reg.write(.A, new);
    cpu.reg.write(.F, if (new == 0) FlagZ else 0);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#OR_A,r8
fn or_(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const val = cpu.reg.read(reg);
            ora(cpu, @truncate(val));
            assert(cpu.ticks == 4);
        }
    }.exec;
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#OR_A,_HL_
fn orhl(cpu: *Cpu) void {
    const hl = cpu.reg.read(.HL);
    const val = cpu.read8(hl);
    ora(cpu, val);
    assert(cpu.ticks == 8);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#CP_A,n8
fn cpa(cpu: *Cpu, val: u8) void {
    const old = cpu.reg.read(.A);
    var flags = cpu.reg.read(.F);

    flags = FlagN;
    if (old == val) {
        flags |= FlagZ;
    }
    if ((old & 0x0F) < (val & 0x0F)) {
        flags |= FlagH;
    }
    if (old < val) {
        flags |= FlagC;
    }
    cpu.reg.write(.F, flags);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#CP_A,r8
fn cp_(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const val = cpu.reg.read(reg);
            cpa(cpu, @truncate(val));
            assert(cpu.ticks == 4);
        }
    }.exec;
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#CP_A,_HL_
fn cphl(cpu: *Cpu) void {
    const hl = cpu.reg.read(.HL);
    const val = cpu.read8(hl);
    cpa(cpu, val);
    assert(cpu.ticks == 8);
}

// todo: cycles should be 20/8
// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#RET_cc
fn ret_cc(comptime flag: u8, comptime invert: bool) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const address = cpu.read16(cpu.reg.sp);
            cpu.cycle();
            cpu.reg.pc +%= 2;
            if (is_flag(cpu, flag, invert)) {
                cpu.reg.pc = address;
                assert(cpu.ticks == 20);
            } else {
                assert(cpu.ticks == 8);
            }
        }
    }.exec;
}

const retnz = ret_cc(FlagZ, false);
const retnc = ret_cc(FlagC, false);
const retz = ret_cc(FlagZ, true);
const retc = ret_cc(FlagC, true);

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#JP_cc,n16
fn jp_cc(comptime flag: u8, comptime invert: bool) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const address = cpu.read16(cpu.reg.pc);
            cpu.reg.pc +%= 2;
            if (is_flag(cpu, flag, invert)) {
                cpu.cycle();
                cpu.reg.pc = address;
                assert(cpu.ticks == 16);
            } else {
                assert(cpu.ticks == 12);
            }
        }
    }.exec;
}

const jpnz = jp_cc(FlagZ, false);
const jpnc = jp_cc(FlagC, false);
const jpz = jp_cc(FlagZ, true);
const jpc = jp_cc(FlagC, true);

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#JP_n16
fn jpa16(cpu: *Cpu) void {
    const address = cpu.read16(cpu.reg.pc);
    cpu.cycle();
    cpu.reg.pc = address;
    assert(cpu.ticks == 16);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#CALL_cc,n16
fn call_cc(comptime flag: u8, comptime invert: bool) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const address = cpu.read16(cpu.reg.pc);
            cpu.reg.pc +%= 2;
            if (is_flag(cpu, flag, invert)) {
                cpu.cycle();
                cpu.write16(cpu.reg.sp - 2, cpu.reg.pc);
                cpu.reg.pc = address;
                assert(cpu.ticks == 24);
            } else {
                assert(cpu.ticks == 12);
            }
        }
    }.exec;
}

const callnz = call_cc(FlagZ, false);
const callnc = call_cc(FlagC, false);
const callz = call_cc(FlagZ, true);
const callc = call_cc(FlagC, true);

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#CALL_n16
fn call(cpu: *Cpu) void {
    const address = cpu.read16(cpu.reg.pc);
    cpu.reg.pc +%= 2;
    cpu.cycle();
    cpu.write16(cpu.reg.sp - 2, cpu.reg.pc);
    cpu.reg.sp -%= 2;
    cpu.reg.pc = address;
    assert(cpu.ticks == 24);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#POP_r16
fn pop(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const address = cpu.read16(cpu.reg.sp);
            cpu.reg.sp +%= 2;
            // pop(.AF) should set flags
            if (reg == .AF) {
                // split A and F, then mask F's low nibble
                const a = @as(u8, @truncate(address >> 8));
                const f = @as(u8, @truncate(address)) & 0xF0;
                cpu.reg.write(.A, a);
                cpu.reg.write(.F, f);
            } else {
                cpu.reg.write(reg, address);
            }
            assert(cpu.ticks == 12);
        }
    }.exec;
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#PUSH_r16
fn push(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            cpu.cycle();
            cpu.reg.sp -%= 2;

            if (reg == .AF) {
                // combine A<<8 | (F & 0xF0)
                const address = (@as(u16, cpu.reg.read(.A)) << 8) | (@as(u16, cpu.reg.read(.F)) & 0xF0);
                cpu.write16(cpu.reg.sp, address);
            } else {
                cpu.write16(cpu.reg.sp, cpu.reg.read(reg));
            }

            assert(cpu.ticks == 16);
        }
    }.exec;
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#RST_vec
fn rst(comptime address: u8) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            cpu.cycle();
            cpu.write16(cpu.reg.sp - 2, cpu.reg.pc);
            cpu.reg.pc = address;
            assert(cpu.ticks == 16);
        }
    }.exec;
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#RET
fn ret(cpu: *Cpu) void {
    // this is basically pop(.SP)
    const address = cpu.read16(cpu.reg.sp);
    cpu.cycle();
    cpu.reg.sp +%= 2;
    cpu.reg.write(.PC, address);
    assert(cpu.ticks == 16);
}

fn cbprefix(cpu: *Cpu) void {
    const opcode = cpu.read8(cpu.reg.pc);
    cpu.reg.pc +%= 1;
    // todo:
    _ = opcode;
    // const instruction: CBInstruction = CBInstructions[opcode];
    // instruction(cpu);
}

fn illegal(cpu: *Cpu) void {
    const opcode = cpu.mmu.read(cpu.reg.pc -% 1);
    std.debug.print(
        \\ Illegal opcode: [{x}]
    , .{opcode});
    cpu.dump();
}

fn notyet(cpu: *Cpu) void {
    const opcode = cpu.mmu.read(cpu.reg.pc -% 1);
    std.debug.print(
        \\ Unimplemented opcode: [{x}]
    , .{opcode});
    cpu.dump();
}

// https://gbdev.io/gb-opcodes/optables/
const Instructions = [_]Instruction{
    // x0, x1, x2, x3, x4, x5, x6, x7, x8, x9, xA, xB, xC, xD, xE, xF
    nop,     ld16(.BC), ldXa(.BC), inc16(.BC), inc8(.B), dec8(.B), ld8(.B), rlca, // 0x
    lda16sp, adhl(.BC), ldaX(.BC), dec16(.BC), inc8(.C), dec8(.C), ld8(.C), rrca,
    stop, ld16(.DE), ldXa(.DE), inc16(.DE), inc8(.D), dec8(.D), ld8(.D), rla, // 1x
    jr,   adhl(.DE), ldaX(.DE), dec16(.DE), inc8(.E), dec8(.E), ld8(.D), rra,
    jrnz, ld16(.HL), ldhlia, inc16(.HL), inc8(.H), dec8(.H), ld8(.H), notyet, // 2x
    jrz,  adhl(.HL), ldahli, dec16(.HL), inc8(.L), dec8(.L), ld8(.L), notyet,
    jrnc, ld16(.SP), ldhlda, inc16(.SP), inchl,    dechl,    ldhl8,   notyet, // 3x
    jrc,  adhl(.SP), ldahld, dec16(.SP), inc8(.A), dec8(.A), ld8(.A), notyet,
    ld(.B, .B), ld(.B, .C), ld(.B, .D), ld(.B, .E), ld(.B, .H), ld(.B, .L), ldXhl(.B), ld(.B, .A), // 4x
    ld(.C, .B), ld(.C, .C), ld(.C, .D), ld(.C, .E), ld(.C, .H), ld(.C, .L), ldXhl(.C), ld(.C, .A),
    ld(.D, .B), ld(.D, .C), ld(.D, .D), ld(.D, .E), ld(.D, .H), ld(.D, .L), ldXhl(.D), ld(.D, .A), // 5x
    ld(.E, .B), ld(.E, .C), ld(.E, .D), ld(.E, .E), ld(.E, .H), ld(.E, .L), ldXhl(.E), ld(.E, .A),
    ld(.H, .B), ld(.H, .C), ld(.H, .D), ld(.H, .E), ld(.H, .H), ld(.H, .L), ldXhl(.H), ld(.H, .A), // 6x
    ld(.L, .B), ld(.L, .C), ld(.L, .D), ld(.L, .E), ld(.L, .H), ld(.L, .L), ldXhl(.L), ld(.L, .A),
    ldhlX(.B),  ldhlX(.C),  ldhlX(.D),  ldhlX(.E),  ldhlX(.H),  ldhlX(.L),  halt,      ldhlX(.A), // 7x
    ld(.A, .B), ld(.A, .C), ld(.A, .D), ld(.A, .E), ld(.A, .H), ld(.A, .L), ldXhl(.A), ld(.A, .A),
    add(.B), add(.C), add(.D), add(.E), add(.H), add(.L), addhl, add(.A), // 8x
    adc(.B), adc(.C), adc(.D), adc(.E), adc(.H), adc(.L), adchl, adc(.A),
    sub(.B), sub(.C), sub(.D), sub(.E), sub(.H), sub(.L), subhl, sub(.A), // 9x
    sbc(.B), sbc(.C), sbc(.D), sbc(.E), sbc(.H), sbc(.L), sbchl, sbc(.A),
    and_(.B), and_(.C), and_(.D), and_(.E), and_(.H), and_(.L), andhl, and_(.A), // Ax
    xor_(.B), xor_(.C), xor_(.D), xor_(.E), xor_(.H), xor_(.L), xorhl, xor_(.A),
    or_(.B), or_(.C), or_(.D), or_(.E), or_(.H), or_(.L), orhl, or_(.A), // Bx
    cp_(.B), cp_(.C), cp_(.D), cp_(.E), cp_(.H), cp_(.L), cphl, cp_(.A),
    retnz, pop(.BC), jpnz, jpa16,    callnz, push(.BC), adda8, rst(0), // Cx
    retz,  ret,      jpz,  cbprefix, callz,  call,      adca8, rst(8),
    retnc, pop(.DE), jpnc, illegal, callnc, push(.DE), suba8, rst(16), // Dx
    retc,  notyet,   jpc,  illegal, callc,  illegal,   sbca8, rst(24),
};

// comptime {
//     assert(Instructions.len == 256);
// }
