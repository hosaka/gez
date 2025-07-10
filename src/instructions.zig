const std = @import("std");
const assert = std.debug.assert;

const Cpu = @import("./cpu.zig").Cpu;
const Reg = @import("./cpu.zig").Reg;

// need to use @enumToInt to get these to work with bitwise ops
// pub const Flag = enum(u8) { FlagZ = 0x80, FlagN = 0x40, FlagH = 0x20, FlagC = 0x10 };
const FlagZ: u8 = 0x80;
const FlagN: u8 = 0x40;
const FlagH: u8 = 0x20;
const FlagC: u8 = 0x10;

pub const Instruction = *const fn (cpu: *Cpu) void;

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
            if (new == 0) {
                flags |= FlagZ;
            }
            if ((old & 0x0F) + 1 > 0x0F) {
                flags |= FlagH;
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
            flags |= FlagN;
            if (new == 0) {
                flags |= FlagZ;
            }
            if ((old & 0x0F) == 0) {
                flags |= FlagH;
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
    const new = (old << 1) | (carry >> 7);
    cpu.reg.write(.A, new);

    var flags: u8 = 0;
    if (carry != 0) {
        flags |= FlagC;
    }
    cpu.reg.write(.F, flags);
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
            // wider int to easily handle overflow checks
            const result = @as(u32, old) + @as(u32, val);
            const new = @as(u16, @truncate(result));
            cpu.reg.write(.HL, new);

            var flags = cpu.reg.read(.F);
            flags &= ~(FlagN | FlagH | FlagC);
            // half-carry, overflow from bit 11
            if ((old & 0x0FFF) + (val & 0x0FFF) > 0x0FFF) {
                flags |= FlagH;
            }
            // full-carry, overflow from bit 15
            if (result > 0xFFFF) {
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
            const addr: u16 = cpu.reg.read(reg);
            const value: u8 = cpu.read8(addr);
            cpu.reg.write(.A, value);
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
    var flags: u8 = 0;
    if (carry != 0) {
        flags |= FlagC;
    }
    cpu.reg.write(.F, flags);
    assert(cpu.ticks == 4);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#STOP
fn stop(cpu: *Cpu) void {
    assert(cpu.ticks == 4);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#RLA
fn rla(cpu: *Cpu) void {
    const old = cpu.reg.read(.A);
    const carry = cpu.reg.read(.F) & FlagC != 0;
    const new: u16 = (old << 1) | @as(u16, @intFromBool(carry));
    cpu.reg.write(.A, new);

    var flags: u8 = 0;
    if ((old & 0x80) != 0) {
        flags |= FlagC;
    }
    cpu.reg.write(.F, flags);
    assert(cpu.ticks == 4);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#DAA
fn daa(cpu: *Cpu) void {
    var a = cpu.reg.read(.A);
    var flags = cpu.reg.read(.F);

    if ((flags & FlagN) == 0) {
        // After addition
        if ((flags & FlagC) != 0 or a > 0x99) {
            a +%= 0x60;
            flags |= FlagC;
        }
        if ((flags & FlagH) != 0 or (a & 0x0F) > 0x09) {
            a +%= 0x06;
        }
    } else {
        // After subtraction
        if ((flags & FlagC) != 0) {
            a -%= 0x60;
        }
        if ((flags & FlagH) != 0) {
            a -%= 0x06;
        }
    }

    flags &= ~(FlagZ | FlagH);
    if (a == 0) {
        flags |= FlagZ;
    }

    cpu.reg.write(.A, a);
    cpu.reg.write(.F, flags);
    assert(cpu.ticks == 4);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#CPL
fn cpl(cpu: *Cpu) void {
    const old = cpu.reg.read(.A);
    const new = ~old;
    cpu.reg.write(.A, new);

    var flags = cpu.reg.read(.F);
    flags |= FlagN | FlagH;
    cpu.reg.write(.F, flags);
    assert(cpu.ticks == 4);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#SCF
fn scf(cpu: *Cpu) void {
    var flags = cpu.reg.read(.F);
    flags &= ~(FlagN | FlagH);
    flags |= FlagC;
    cpu.reg.write(.F, flags);
    assert(cpu.ticks == 4);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#CCF
fn ccf(cpu: *Cpu) void {
    var flags = cpu.reg.read(.F);
    flags &= ~(FlagN | FlagH);
    flags ^= FlagC;
    cpu.reg.write(.F, flags);
    assert(cpu.ticks == 4);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#JR_n16
fn jr(cpu: *Cpu) void {
    const offset = cpu.read8(cpu.reg.pc);
    cpu.reg.pc +%= 1;
    cpu.cycle();
    cpu.reg.pc = apply_offset(cpu.reg.pc, offset);
    assert(cpu.ticks == 12);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#RRA
fn rra(cpu: *Cpu) void {
    const old = cpu.reg.read(.A);
    const carry = (cpu.reg.read(.F) & FlagC) != 0;
    const new: u16 = (old >> 1) | (@as(u16, @intFromBool(carry)) << 7);
    cpu.reg.write(.A, new);

    var flags: u8 = 0;
    if (old & 1 != 0) {
        flags |= FlagC;
    }
    cpu.reg.write(.F, flags);
    assert(cpu.ticks == 4);
}

fn is_flag(cpu: *Cpu, comptime flag: u8, comptime when_set: bool) bool {
    const flag_set = (cpu.reg.read(.F) & flag) != 0;
    return if (when_set) flag_set else !flag_set;
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#JR_cc,n16
fn jr_cc(comptime flag: u8, comptime when_set: bool) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const offset = cpu.read8(cpu.reg.pc);
            cpu.reg.pc +%= 1;
            if (is_flag(cpu, flag, when_set)) {
                cpu.cycle();
                cpu.reg.pc = apply_offset(cpu.reg.pc, offset);
                assert(cpu.ticks == 12);
            } else {
                assert(cpu.ticks == 8);
            }
        }
    }.exec;
}

const jrz = jr_cc(FlagZ, true);
const jrnz = jr_cc(FlagZ, false);
const jrc = jr_cc(FlagC, true);
const jrnc = jr_cc(FlagC, false);

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#LD__HLI_,A
fn ldhlia(cpu: *Cpu) void {
    const hl = cpu.reg.read(.HL);
    const a = cpu.reg.read(.A);
    cpu.write8(hl, @truncate(a));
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
    assert(cpu.ticks == 8);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#INC__HL_
fn inchl(cpu: *Cpu) void {
    const hl = cpu.reg.read(.HL);
    const old = cpu.read8(hl);
    const new = old +% 1;
    cpu.write8(hl, new);

    var flags = cpu.reg.read(.F);
    flags &= ~(FlagZ | FlagN | FlagH);
    if (new == 0) {
        flags |= FlagZ;
    }
    if ((old & 0x0F) + 1 > 0x0F) {
        flags |= FlagH;
    }
    cpu.reg.write(.F, flags);
    assert(cpu.ticks == 12);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#DEC__HL_
fn dechl(cpu: *Cpu) void {
    const hl = cpu.reg.read(.HL);
    const old = cpu.read8(hl);
    const new = old -% 1;
    cpu.write8(hl, new);

    var flags = cpu.reg.read(.F);
    flags &= ~(FlagZ | FlagH);
    flags |= FlagN;
    if (new == 0) {
        flags |= FlagZ;
    }
    if ((old & 0x0F) == 0) {
        flags |= FlagH;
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
    const result = old + @as(u16, val);
    const new = @as(u8, @truncate(result));
    cpu.reg.write(.A, new);

    var flags = cpu.reg.read(.F);
    flags &= ~(FlagZ | FlagN | FlagH | FlagC);
    if (new == 0) {
        flags |= FlagZ;
    }
    // half-carry, overflow from bit 3
    if ((old & 0x0F) + (val & 0x0F) > 0x0F) {
        flags |= FlagH;
    }
    // full-carry, overflow from bit 7
    if (result > 0xFF) {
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
    const result = old + @as(u16, val) + @as(u16, carry);
    const new = @as(u8, @truncate(result));
    cpu.reg.write(.A, new);

    flags = 0;
    if (new == 0) {
        flags |= FlagZ;
    }
    if ((old & 0xF) + (val & 0xF) + carry > 0xF) {
        flags |= FlagH;
    }
    if (result > 0xFF) {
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
    const result = old - @as(u16, val);
    const new = @as(u8, @truncate(result));
    cpu.reg.write(.A, new);

    var flags: u8 = FlagN;
    if (new == 0) {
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
    const old_flags = cpu.reg.read(.F);

    const carry = @intFromBool((old_flags & FlagC) != 0);
    const result = old - @as(u16, val) - @as(u16, carry);
    const new = @as(u8, @truncate(result));
    cpu.reg.write(.A, new);

    var flags: u8 = FlagN;
    if (new == 0) {
        flags |= FlagZ;
    }
    if ((old & 0x0F) < ((val & 0x0F) + carry)) {
        flags |= FlagH;
    }
    if (@as(u16, old) < (@as(u16, val) + @as(u16, carry))) {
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
    const result = old - @as(u16, val);
    const new = @as(u8, @truncate(result));

    var flags: u8 = FlagN;
    if (new == 0) {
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

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#RET_cc
fn ret_cc(comptime flag: u8, comptime when_set: bool) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            cpu.cycle();
            if (is_flag(cpu, flag, when_set)) {
                const address = cpu.read16(cpu.reg.sp);
                cpu.reg.sp +%= 2;
                cpu.reg.pc = address;
                assert(cpu.ticks == 20);
            } else {
                assert(cpu.ticks == 8);
            }
        }
    }.exec;
}

const retz = ret_cc(FlagZ, true);
const retnz = ret_cc(FlagZ, false);
const retc = ret_cc(FlagC, true);
const retnc = ret_cc(FlagC, false);

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#JP_cc,n16
fn jp_cc(comptime flag: u8, comptime when_set: bool) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const address = cpu.read16(cpu.reg.pc);
            cpu.reg.pc +%= 2;
            if (is_flag(cpu, flag, when_set)) {
                cpu.cycle();
                cpu.reg.pc = address;
                assert(cpu.ticks == 16);
            } else {
                assert(cpu.ticks == 12);
            }
        }
    }.exec;
}

const jpz = jp_cc(FlagZ, true);
const jpnz = jp_cc(FlagZ, false);
const jpc = jp_cc(FlagC, true);
const jpnc = jp_cc(FlagC, false);

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#JP_n16
fn jpa16(cpu: *Cpu) void {
    const address = cpu.read16(cpu.reg.pc);
    cpu.cycle();
    cpu.reg.pc = address;
    assert(cpu.ticks == 16);
}

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#CALL_cc,n16
fn call_cc(comptime flag: u8, comptime when_set: bool) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const address = cpu.read16(cpu.reg.pc);
            cpu.reg.pc +%= 2;
            if (is_flag(cpu, flag, when_set)) {
                cpu.cycle();
                cpu.reg.sp -%= 2;
                cpu.write16(cpu.reg.sp, cpu.reg.pc);
                cpu.reg.pc = address;
                assert(cpu.ticks == 24);
            } else {
                assert(cpu.ticks == 12);
            }
        }
    }.exec;
}

const callz = call_cc(FlagZ, true);
const callnz = call_cc(FlagZ, false);
const callc = call_cc(FlagC, true);
const callnc = call_cc(FlagC, false);

// https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7#CALL_n16
fn call(cpu: *Cpu) void {
    const address = cpu.read16(cpu.reg.pc);
    cpu.reg.pc +%= 2;
    cpu.cycle();
    cpu.reg.sp -%= 2;
    cpu.write16(cpu.reg.sp, cpu.reg.pc);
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
            cpu.reg.sp -%= 2;
            cpu.write16(cpu.reg.sp, cpu.reg.pc);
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

// https://rgbds.gbdev.io/docs/v0.9.2/gbz80.7#LDH__n16_,A
fn ldh8a(cpu: *Cpu) void {
    const offset = cpu.read8(cpu.reg.pc);
    cpu.reg.pc +%= 1;
    cpu.write8(0xFF00 + @as(u16, offset), @truncate(cpu.reg.read(.A)));
    assert(cpu.ticks == 12);
}

// https://rgbds.gbdev.io/docs/v0.9.2/gbz80.7#LDH__C_,A
fn ldhca(cpu: *Cpu) void {
    cpu.write8(0xFF00 + @as(u16, @truncate(cpu.reg.read(.C))), @truncate(cpu.reg.read(.A)));
    assert(cpu.ticks == 8);
}

// https://rgbds.gbdev.io/docs/v0.9.2/gbz80.7#LD__n16_,A
fn ld16a(cpu: *Cpu) void {
    const address = cpu.read16(cpu.reg.pc);
    cpu.reg.pc +%= 2;
    cpu.write8(address, @truncate(cpu.reg.read(.A)));
    assert(cpu.ticks == 16);
}

// https://rgbds.gbdev.io/docs/v0.9.2/gbz80.7#LDH_A,_n16_
fn ldha8(cpu: *Cpu) void {
    const offset = cpu.read8(cpu.reg.pc);
    cpu.reg.pc +%= 1;
    cpu.reg.write(.A, cpu.read8(0xFF00 + @as(u16, offset)));
    assert(cpu.ticks == 12);
}

// https://rgbds.gbdev.io/docs/v0.9.2/gbz80.7#LDH_A,_C_
fn ldhac(cpu: *Cpu) void {
    cpu.reg.write(.A, cpu.read8(0xFF00 + @as(u16, @truncate(cpu.reg.read(.C)))));
    assert(cpu.ticks == 8);
}

// https://rgbds.gbdev.io/docs/v0.9.2/gbz80.7#LD_A,_n16_
fn lda16(cpu: *Cpu) void {
    const address = cpu.read16(cpu.reg.pc);
    cpu.reg.pc +%= 2;
    cpu.reg.write(.A, cpu.read8(address));
    assert(cpu.ticks == 16);
}

// https://rgbds.gbdev.io/docs/v0.9.2/gbz80.7#ADD_SP,e8
fn addsp8(cpu: *Cpu) void {
    const offset: i8 = @bitCast(cpu.read8(cpu.reg.pc));
    cpu.reg.pc +%= 1;

    const old_sp = cpu.reg.sp;
    const new_sp = @as(u32, @intCast(old_sp)) + @as(u32, @bitCast(@as(i32, @intCast(offset))));
    cpu.reg.sp = @intCast(new_sp);

    cpu.cycle();
    cpu.cycle();

    var flags: u8 = 0;
    if (((old_sp & 0x0F) + (@as(u16, @as(u8, @bitCast(offset))) & 0x0F)) > 0x0F) {
        flags |= FlagH;
    }
    if (((old_sp & 0xFF) + (@as(u16, @as(u8, @bitCast(offset))) & 0xFF)) > 0xFF) {
        flags |= FlagC;
    }
    cpu.reg.write(.F, flags);

    assert(cpu.ticks == 16);
}

// https://rgbds.gbdev.io/docs/v0.9.2/gbz80.7#JP_HL
fn jphl(cpu: *Cpu) void {
    cpu.reg.pc = cpu.reg.read(.HL);
    assert(cpu.ticks == 4);
}

// https://rgbds.gbdev.io/docs/v0.9.2/gbz80.7#LD_HL,SP+e8
fn ldhlsp8(cpu: *Cpu) void {
    const offset: i8 = @bitCast(cpu.read8(cpu.reg.pc));
    cpu.reg.pc +%= 1;

    const old_sp = cpu.reg.sp;
    const new_hl = @as(u32, @intCast(old_sp)) + @as(u32, @bitCast(@as(i32, @intCast(offset))));
    cpu.reg.write(.HL, @intCast(new_hl));

    cpu.cycle();

    var flags: u8 = 0;
    if (((old_sp & 0x0F) + (@as(u16, @as(u8, @bitCast(offset))) & 0x0F)) > 0x0F) {
        flags |= FlagH;
    }
    if (((old_sp & 0xFF) + (@as(u16, @as(u8, @bitCast(offset))) & 0xFF)) > 0xFF) {
        flags |= FlagC;
    }
    cpu.reg.write(.F, flags);

    assert(cpu.ticks == 12);
}

// https://rgbds.gbdev.io/docs/v0.9.2/gbz80.7#LD_SP,HL
fn ldsphl(cpu: *Cpu) void {
    cpu.reg.sp = cpu.reg.read(.HL);
    cpu.cycle();
    assert(cpu.ticks == 8);
}

// https://rgbds.gbdev.io/docs/v0.9.2/gbz80.7#DI
fn di(cpu: *Cpu) void {
    // disable interrupts - would need IME flag in CPU struct
    assert(cpu.ticks == 4);
}

// https://rgbds.gbdev.io/docs/v0.9.2/gbz80.7#EI
fn ei(cpu: *Cpu) void {
    // dnable interrupts - would need IME flag in CPU struct
    assert(cpu.ticks == 4);
}

// https://rgbds.gbdev.io/docs/v0.9.2/gbz80.7#RETI
fn reti(cpu: *Cpu) void {
    const address = cpu.read16(cpu.reg.sp);
    cpu.cycle();
    cpu.reg.sp +%= 2;
    cpu.reg.write(.PC, address);
    // enable interrupts (would need IME flag implementation)
    assert(cpu.ticks == 16);
}

// https://rgbds.gbdev.io/docs/v0.9.2/gbz80.7#AND_A,n8
fn anda8(cpu: *Cpu) void {
    const val = cpu.read8(cpu.reg.pc);
    cpu.reg.pc +%= 1;
    const old = cpu.reg.read(.A);
    const new = old & val;
    cpu.reg.write(.A, new);

    var flags: u8 = FlagH; // always set for AND
    if (new == 0) {
        flags |= FlagZ;
    }
    cpu.reg.write(.F, flags);
    assert(cpu.ticks == 8);
}

// https://rgbds.gbdev.io/docs/v0.9.2/gbz80.7#XOR_A,n8
fn xora8(cpu: *Cpu) void {
    const val = cpu.read8(cpu.reg.pc);
    cpu.reg.pc +%= 1;
    const old = cpu.reg.read(.A);
    const new = old ^ val;
    cpu.reg.write(.A, new);

    var flags: u8 = 0;
    if (new == 0) {
        flags |= FlagZ;
    }
    cpu.reg.write(.F, flags);
    assert(cpu.ticks == 8);
}

// https://rgbds.gbdev.io/docs/v0.9.2/gbz80.7#OR_A,n8
fn ora8(cpu: *Cpu) void {
    const val = cpu.read8(cpu.reg.pc);
    cpu.reg.pc +%= 1;
    const old = cpu.reg.read(.A);
    const new = old | val;
    cpu.reg.write(.A, new);

    var flags: u8 = 0;
    if (new == 0) {
        flags |= FlagZ;
    }
    cpu.reg.write(.F, flags);
    assert(cpu.ticks == 8);
}

// https://rgbds.gbdev.io/docs/v0.9.2/gbz80.7#CP_A,n8
fn cpa8(cpu: *Cpu) void {
    const val = cpu.read8(cpu.reg.pc);
    cpu.reg.pc +%= 1;
    const old = cpu.reg.read(.A);

    var flags: u8 = FlagN; // is always set for CP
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
    assert(cpu.ticks == 8);
}

// 0xCB prefixed instructions
fn cbprefix(cpu: *Cpu) void {
    const opcode = cpu.read8(cpu.reg.pc);
    cpu.reg.pc +%= 1;
    const instruction: Instruction = CBInstructions[opcode];
    instruction(cpu);
}

fn rlc(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const old = if (reg == .HL) cpu.read8(cpu.reg.read(.HL)) else @as(u8, @truncate(cpu.reg.read(reg)));
            const new = (old << 1) | (old >> 7);

            if (reg == .HL) {
                cpu.write8(cpu.reg.read(.HL), new);
                assert(cpu.ticks == 16);
            } else {
                cpu.reg.write(reg, new);
                assert(cpu.ticks == 8);
            }

            var flags: u8 = 0;
            if (new == 0) {
                flags |= FlagZ;
            }
            if ((old & 0x80) != 0) {
                flags |= FlagC;
            }
            cpu.reg.write(.F, flags);
        }
    }.exec;
}

fn rrc(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const old = if (reg == .HL) cpu.read8(cpu.reg.read(.HL)) else @as(u8, @truncate(cpu.reg.read(reg)));
            const new = (old >> 1) | (old << 7);

            if (reg == .HL) {
                cpu.write8(cpu.reg.read(.HL), new);
                assert(cpu.ticks == 16);
            } else {
                cpu.reg.write(reg, new);
                assert(cpu.ticks == 8);
            }

            var flags: u8 = 0;
            if (new == 0) {
                flags |= FlagZ;
            }
            if ((old & 0x01) != 0) {
                flags |= FlagC;
            }
            cpu.reg.write(.F, flags);
        }
    }.exec;
}

fn rl(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const old = if (reg == .HL) cpu.read8(cpu.reg.read(.HL)) else @as(u8, @truncate(cpu.reg.read(reg)));
            const carry = if ((cpu.reg.read(.F) & FlagC) != 0) @as(u8, 1) else @as(u8, 0);
            const new = (old << 1) | carry;

            if (reg == .HL) {
                cpu.write8(cpu.reg.read(.HL), new);
                assert(cpu.ticks == 16);
            } else {
                cpu.reg.write(reg, new);
                assert(cpu.ticks == 8);
            }

            var flags: u8 = 0;
            if (new == 0) {
                flags |= FlagZ;
            }
            if ((old & 0x80) != 0) {
                flags |= FlagC;
            }
            cpu.reg.write(.F, flags);
        }
    }.exec;
}

fn rr(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const old = if (reg == .HL) cpu.read8(cpu.reg.read(.HL)) else @as(u8, @truncate(cpu.reg.read(reg)));
            const carry = if ((cpu.reg.read(.F) & FlagC) != 0) @as(u8, 0x80) else @as(u8, 0);
            const new = (old >> 1) | carry;

            if (reg == .HL) {
                cpu.write8(cpu.reg.read(.HL), new);
                assert(cpu.ticks == 16);
            } else {
                cpu.reg.write(reg, new);
                assert(cpu.ticks == 8);
            }

            var flags: u8 = 0;
            if (new == 0) {
                flags |= FlagZ;
            }
            if ((old & 0x01) != 0) {
                flags |= FlagC;
            }
            cpu.reg.write(.F, flags);
        }
    }.exec;
}

fn sla(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const old = if (reg == .HL) cpu.read8(cpu.reg.read(.HL)) else @as(u8, @truncate(cpu.reg.read(reg)));
            const new = old << 1;

            if (reg == .HL) {
                cpu.write8(cpu.reg.read(.HL), new);
                assert(cpu.ticks == 16);
            } else {
                cpu.reg.write(reg, new);
                assert(cpu.ticks == 8);
            }

            var flags: u8 = 0;
            if (new == 0) {
                flags |= FlagZ;
            }
            if ((old & 0x80) != 0) {
                flags |= FlagC;
            }
            cpu.reg.write(.F, flags);
        }
    }.exec;
}

fn sra(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const old = if (reg == .HL) cpu.read8(cpu.reg.read(.HL)) else @as(u8, @truncate(cpu.reg.read(reg)));
            const new = (old >> 1) | (old & 0x80);

            if (reg == .HL) {
                cpu.write8(cpu.reg.read(.HL), new);
                assert(cpu.ticks == 16);
            } else {
                cpu.reg.write(reg, new);
                assert(cpu.ticks == 8);
            }

            var flags: u8 = 0;
            if (new == 0) {
                flags |= FlagZ;
            }
            if ((old & 0x01) != 0) {
                flags |= FlagC;
            }
            cpu.reg.write(.F, flags);
        }
    }.exec;
}

fn swap(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const old = if (reg == .HL) cpu.read8(cpu.reg.read(.HL)) else @as(u8, @truncate(cpu.reg.read(reg)));
            const new = ((old & 0x0F) << 4) | ((old & 0xF0) >> 4);

            if (reg == .HL) {
                cpu.write8(cpu.reg.read(.HL), new);
                assert(cpu.ticks == 16);
            } else {
                cpu.reg.write(reg, new);
                assert(cpu.ticks == 8);
            }

            var flags: u8 = 0;
            if (new == 0) {
                flags |= FlagZ;
            }
            cpu.reg.write(.F, flags);
        }
    }.exec;
}

fn srl(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const old = if (reg == .HL) cpu.read8(cpu.reg.read(.HL)) else @as(u8, @truncate(cpu.reg.read(reg)));
            const new = old >> 1;

            if (reg == .HL) {
                cpu.write8(cpu.reg.read(.HL), new);
                assert(cpu.ticks == 16);
            } else {
                cpu.reg.write(reg, new);
                assert(cpu.ticks == 8);
            }

            var flags: u8 = 0;
            if (new == 0) {
                flags |= FlagZ;
            }
            if ((old & 0x01) != 0) {
                flags |= FlagC;
            }
            cpu.reg.write(.F, flags);
        }
    }.exec;
}

fn bit(comptime bit_num: u3, comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const val = if (reg == .HL) cpu.read8(cpu.reg.read(.HL)) else @as(u8, @truncate(cpu.reg.read(reg)));
            const bit_mask = @as(u8, 1) << bit_num;

            var flags = cpu.reg.read(.F) & FlagC; // Preserve carry flag
            flags |= FlagH; // H flag is always set
            if ((val & bit_mask) == 0) {
                flags |= FlagZ;
            }
            cpu.reg.write(.F, flags);

            if (reg == .HL) {
                assert(cpu.ticks == 12);
            } else {
                assert(cpu.ticks == 8);
            }
        }
    }.exec;
}

fn res(comptime bit_num: u3, comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const old = if (reg == .HL) cpu.read8(cpu.reg.read(.HL)) else @as(u8, @truncate(cpu.reg.read(reg)));
            const bit_mask = @as(u8, 1) << bit_num;
            const new = old & ~bit_mask;

            if (reg == .HL) {
                cpu.write8(cpu.reg.read(.HL), new);
                assert(cpu.ticks == 16);
            } else {
                cpu.reg.write(reg, new);
                assert(cpu.ticks == 8);
            }
        }
    }.exec;
}

fn set(comptime bit_num: u3, comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            const old = if (reg == .HL) cpu.read8(cpu.reg.read(.HL)) else @as(u8, @truncate(cpu.reg.read(reg)));
            const bit_mask = @as(u8, 1) << bit_num;
            const new = old | bit_mask;

            if (reg == .HL) {
                cpu.write8(cpu.reg.read(.HL), new);
                assert(cpu.ticks == 16);
            } else {
                cpu.reg.write(reg, new);
                assert(cpu.ticks == 8);
            }
        }
    }.exec;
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

fn apply_offset(addr: u16, offset: u8) u16 {
    return @intCast(@as(i16, @intCast(addr)) + @as(i16, @intCast(@as(i8, @bitCast(offset)))));
}

// https://gbdev.io/gb-opcodes/optables/
pub const Instructions = [_]Instruction{
    // x0, x1, x2, x3, x4, x5, x6, x7, x8, x9, xA, xB, xC, xD, xE, xF
    nop,     ld16(.BC), ldXa(.BC), inc16(.BC), inc8(.B), dec8(.B), ld8(.B), rlca, // 0x
    lda16sp, adhl(.BC), ldaX(.BC), dec16(.BC), inc8(.C), dec8(.C), ld8(.C), rrca,
    stop, ld16(.DE), ldXa(.DE), inc16(.DE), inc8(.D), dec8(.D), ld8(.D), rla, // 1x
    jr,   adhl(.DE), ldaX(.DE), dec16(.DE), inc8(.E), dec8(.E), ld8(.E), rra,
    jrnz, ld16(.HL), ldhlia, inc16(.HL), inc8(.H), dec8(.H), ld8(.H), daa, // 2x
    jrz,  adhl(.HL), ldahli, dec16(.HL), inc8(.L), dec8(.L), ld8(.L), cpl,
    jrnc, ld16(.SP), ldhlda, inc16(.SP), inchl,    dechl,    ldhl8,   scf, // 3x
    jrc,  adhl(.SP), ldahld, dec16(.SP), inc8(.A), dec8(.A), ld8(.A), ccf,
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
    retc,  reti,     jpc,  illegal, callc,  illegal,   sbca8, rst(24),
    ldh8a,  pop(.HL), ldhca, illegal, illegal, push(.HL), anda8, rst(32), // Ex
    addsp8, jphl,     ld16a, illegal, illegal, illegal,   xora8, rst(40),
    ldha8,   pop(.AF), ldhac, di, illegal, push(.AF), ora8, rst(48), // Fx
    ldhlsp8, ldsphl,   lda16, ei, illegal, illegal,   cpa8, rst(56),
};

pub const InstructionNames = [256]*const [11]u8{
    // x0, x1, x2, x3, x4, x5, x6, x7, x8, x9, xA, xB, xC, xD, xE, xF
    "NOP        ", "LD BC,n16  ", "LD [BC],A  ", "INC BC     ", "INC B      ", "DEC B      ", "LD B,n8    ", "RLCA       ", // 0x
    "LD [a16],SP", "ADD HL,BC  ", "LD A,[BC]  ", "DEC BC     ", "INC C      ", "DEC C      ", "LD C,n8    ", "RRCA       ",
    "STOP n8    ", "LD DE,n16  ", "LD [DE],A  ", "INC DE     ", "INC D      ", "DEC D      ", "LD D,n8    ", "RLA        ", // 1x
    "JR e8      ", "ADD HL,DE  ", "LD A,[DE]  ", "DEC DE     ", "INC E      ", "DEC E      ", "LD E,n8    ", "RRA        ",
    "JR NZ,e8   ", "LD HL,n16  ", "LD [HL+],A ", "INC HL     ", "INC H      ", "DEC H      ", "LD H,n8    ", "DAA        ", // 2x
    "JR Z,e8    ", "ADD HL,HL  ", "LD A,[HL+] ", "DEC HL     ", "INC L      ", "DEC L      ", "LD L,n8    ", "CPL        ",
    "JR NC,e8   ", "LD SP,n16  ", "LD [HL-],A ", "INC SP     ", "INC [HL]   ", "DEC [HL]   ", "LD [HL],n8 ", "SCF        ", // 3x
    "JR C,e8    ", "ADD HL,SP  ", "LD A,[HL-] ", "DEC SP     ", "INC A      ", "DEC A      ", "LD A,n8    ", "CCF        ",
    "LD B,B     ", "LD B,C     ", "LD B,D     ", "LD B,E     ", "LD B,H     ", "LD B,L     ", "LD B,[HL]  ", "LD B,A     ", // 4x
    "LD C,B     ", "LD C,C     ", "LD C,D     ", "LD C,E     ", "LD C,H     ", "LD C,L     ", "LD C,[HL]  ", "LD C,A     ",
    "LD D,B     ", "LD D,C     ", "LD D,D     ", "LD D,E     ", "LD D,H     ", "LD D,L     ", "LD D,[HL]  ", "LD D,A     ", // 5x
    "LD E,B     ", "LD E,C     ", "LD E,D     ", "LD E,E     ", "LD E,H     ", "LD E,L     ", "LD E,[HL]  ", "LD E,A     ",
    "LD H,B     ", "LD H,C     ", "LD H,D     ", "LD H,E     ", "LD H,H     ", "LD H,L     ", "LD H,[HL]  ", "LD H,A     ", // 6x
    "LD L,B     ", "LD L,C     ", "LD L,D     ", "LD L,E     ", "LD L,H     ", "LD L,L     ", "LD L,[HL]  ", "LD L,A     ",
    "LD [HL],B  ", "LD [HL],C  ", "LD [HL],D  ", "LD [HL],E  ", "LD [HL],H  ", "LD [HL],L  ", "HALT       ", "LD [HL],A  ", // 7x
    "LD A,B     ", "LD A,C     ", "LD A,D     ", "LD A,E     ", "LD A,H     ", "LD A,L     ", "LD A,[HL]  ", "LD A,A     ",
    "ADD A,B    ", "ADD A,C    ", "ADD A,D    ", "ADD A,E    ", "ADD A,H    ", "ADD A,L    ", "ADD A,[HL] ", "ADD A,A    ", // 8x
    "ADC A,B    ", "ADC A,C    ", "ADC A,D    ", "ADC A,E    ", "ADC A,H    ", "ADC A,L    ", "ADC A,[HL] ", "ADC A,A    ",
    "SUB A,B    ", "SUB A,C    ", "SUB A,D    ", "SUB A,E    ", "SUB A,H    ", "SUB A,L    ", "SUB A,[HL] ", "SUB A,A    ", // 9x
    "SBC A,B    ", "SBC A,C    ", "SBC A,D    ", "SBC A,E    ", "SBC A,H    ", "SBC A,L    ", "SBC A,[HL] ", "SBC A,A    ",
    "AND A,B    ", "AND A,C    ", "AND A,D    ", "AND A,E    ", "AND A,H    ", "AND A,L    ", "AND A,[HL] ", "AND A,A    ", // Ax
    "XOR A,B    ", "XOR A,C    ", "XOR A,D    ", "XOR A,E    ", "XOR A,H    ", "XOR A,L    ", "XOR A,[HL] ", "XOR A,A    ",
    "OR A,B     ", "OR A,C     ", "OR A,D     ", "OR A,E     ", "OR A,H     ", "OR A,L     ", "OR A,[HL]  ", "OR A,A     ", // Bx
    "CP A,B     ", "CP A,C     ", "CP A,D     ", "CP A,E     ", "CP A,H     ", "CP A,L     ", "CP A,[HL]  ", "CP A,A     ",
    "RET NZ     ", "POP BC     ", "JP NZ,a16  ", "JP a16     ", "CALL NZ,a16", "PUSH BC    ", "ADD A,n8   ", "RST $00    ", // Cx
    "RET Z      ", "RET        ", "JP Z,a16   ", "PREFIX     ", "CALL Z,a16 ", "CALL a16   ", "ADC A,n8   ", "RST $08    ",
    "RET NC     ", "POP DE     ", "JP NC,a16  ", "ILLEGAL    ", "CALL NC,a16", "PUSH DE    ", "SUB A,n8   ", "RST $10    ", // Dx
    "RET C      ", "RETI       ", "JP C,a16   ", "ILLEGAL    ", "CALL C,a16 ", "ILLEGAL    ", "SBC A,n8   ", "RST $18    ",
    "LDH [a8],A ", "POP HL     ", "LDH [C],A  ", "ILLEGAL    ", "ILLEGAL    ", "PUSH HL    ", "AND A,n8   ", "RST $20    ", // Ex
    "ADD SP,e8  ", "JP HL      ", "LD [a16],A ", "ILLEGAL    ", "ILLEGAL    ", "ILLEGAL    ", "XOR A,n8   ", "RST $28    ",
    "LDH A,[a8] ", "POP AF     ", "LDH A,[C]  ", "DI         ", "ILLEGAL    ", "PUSH AF    ", "OR A,n8    ", "RST $30    ", // Fx
    "LD HL,SP+e8", "LD SP,HL   ", "LD A,[a16] ", "EI         ", "ILLEGAL    ", "ILLEGAL    ", "CP A,n8    ", "RST $38    ",
};

comptime {
    assert(Instructions.len == 256);
    assert(InstructionNames.len == 256);
}

const CBInstructions = [_]Instruction{
    // x0, x1, x2, x3, x4, x5, x6, x7, x8, x9, xA, xB, xC, xD, xE, xF
    rlc(.B), rlc(.C), rlc(.D), rlc(.E), rlc(.H), rlc(.L), rlc(.HL), rlc(.A), // 0x
    rrc(.B), rrc(.C), rrc(.D), rrc(.E), rrc(.H), rrc(.L), rrc(.HL), rrc(.A),
    rl(.B), rl(.C), rl(.D), rl(.E), rl(.H), rl(.L), rl(.HL), rl(.A), // 1x
    rr(.B), rr(.C), rr(.D), rr(.E), rr(.H), rr(.L), rr(.HL), rr(.A),
    sla(.B), sla(.C), sla(.D), sla(.E), sla(.H), sla(.L), sla(.HL), sla(.A), // 2x
    sra(.B), sra(.C), sra(.D), sra(.E), sra(.H), sra(.L), sra(.HL), sra(.A),
    swap(.B), swap(.C), swap(.D), swap(.E), swap(.H), swap(.L), swap(.HL), swap(.A), // 3x
    srl(.B),  srl(.C),  srl(.D),  srl(.E),  srl(.H),  srl(.L),  srl(.HL),  srl(.A),
    bit(0, .B), bit(0, .C), bit(0, .D), bit(0, .E), bit(0, .H), bit(0, .L), bit(0, .HL), bit(0, .A), // 4x
    bit(1, .B), bit(1, .C), bit(1, .D), bit(1, .E), bit(1, .H), bit(1, .L), bit(1, .HL), bit(1, .A),
    bit(2, .B), bit(2, .C), bit(2, .D), bit(2, .E), bit(2, .H), bit(2, .L), bit(2, .HL), bit(2, .A), // 5x
    bit(3, .B), bit(3, .C), bit(3, .D), bit(3, .E), bit(3, .H), bit(3, .L), bit(3, .HL), bit(3, .A),
    bit(4, .B), bit(4, .C), bit(4, .D), bit(4, .E), bit(4, .H), bit(4, .L), bit(4, .HL), bit(4, .A), // 6x
    bit(5, .B), bit(5, .C), bit(5, .D), bit(5, .E), bit(5, .H), bit(5, .L), bit(5, .HL), bit(5, .A),
    bit(6, .B), bit(6, .C), bit(6, .D), bit(6, .E), bit(6, .H), bit(6, .L), bit(6, .HL), bit(6, .A), // 7x
    bit(7, .B), bit(7, .C), bit(7, .D), bit(7, .E), bit(7, .H), bit(7, .L), bit(7, .HL), bit(7, .A),
    res(0, .B), res(0, .C), res(0, .D), res(0, .E), res(0, .H), res(0, .L), res(0, .HL), res(0, .A), // 8x
    res(1, .B), res(1, .C), res(1, .D), res(1, .E), res(1, .H), res(1, .L), res(1, .HL), res(1, .A),
    res(2, .B), res(2, .C), res(2, .D), res(2, .E), res(2, .H), res(2, .L), res(2, .HL), res(2, .A), // 9x
    res(3, .B), res(3, .C), res(3, .D), res(3, .E), res(3, .H), res(3, .L), res(3, .HL), res(3, .A),
    res(4, .B), res(4, .C), res(4, .D), res(4, .E), res(4, .H), res(4, .L), res(4, .HL), res(4, .A), // Ax
    res(5, .B), res(5, .C), res(5, .D), res(5, .E), res(5, .H), res(5, .L), res(5, .HL), res(5, .A),
    res(6, .B), res(6, .C), res(6, .D), res(6, .E), res(6, .H), res(6, .L), res(6, .HL), res(6, .A), // Bx
    res(7, .B), res(7, .C), res(7, .D), res(7, .E), res(7, .H), res(7, .L), res(7, .HL), res(7, .A),
    set(0, .B), set(0, .C), set(0, .D), set(0, .E), set(0, .H), set(0, .L), set(0, .HL), set(0, .A), // Cx
    set(1, .B), set(1, .C), set(1, .D), set(1, .E), set(1, .H), set(1, .L), set(1, .HL), set(1, .A),
    set(2, .B), set(2, .C), set(2, .D), set(2, .E), set(2, .H), set(2, .L), set(2, .HL), set(2, .A), // Dx
    set(3, .B), set(3, .C), set(3, .D), set(3, .E), set(3, .H), set(3, .L), set(3, .HL), set(3, .A),
    set(4, .B), set(4, .C), set(4, .D), set(4, .E), set(4, .H), set(4, .L), set(4, .HL), set(4, .A), // Ex
    set(5, .B), set(5, .C), set(5, .D), set(5, .E), set(5, .H), set(5, .L), set(5, .HL), set(5, .A),
    set(6, .B), set(6, .C), set(6, .D), set(6, .E), set(6, .H), set(6, .L), set(6, .HL), set(6, .A), // Fx
    set(7, .B), set(7, .C), set(7, .D), set(7, .E), set(7, .H), set(7, .L), set(7, .HL), set(7, .A),
};

pub const CBInstructionNames = [256]*const [11]u8{
    // x0, x1, x2, x3, x4, x5, x6, x7, x8, x9, xA, xB, xC, xD, xE, xF
    "RLC B      ", "RLC C      ", "RLC D      ", "RLC E      ", "RLC H      ", "RLC L      ", "RLC [HL]   ", "RLC A      ", // 0x
    "RRC B      ", "RRC C      ", "RRC D      ", "RRC E      ", "RRC H      ", "RRC L      ", "RRC [HL]   ", "RRC A      ",
    "RL B       ", "RL C       ", "RL D       ", "RL E       ", "RL H       ", "RL L       ", "RL [HL]    ", "RL A       ", // 1x
    "RR B       ", "RR C       ", "RR D       ", "RR E       ", "RR H       ", "RR L       ", "RR [HL]    ", "RR A       ",
    "SLA B      ", "SLA C      ", "SLA D      ", "SLA E      ", "SLA H      ", "SLA L      ", "SLA [HL]   ", "SLA A      ", // 2x
    "SRA B      ", "SRA C      ", "SRA D      ", "SRA E      ", "SRA H      ", "SRA L      ", "SRA [HL]   ", "SRA A      ",
    "SWAP B     ", "SWAP C     ", "SWAP D     ", "SWAP E     ", "SWAP H     ", "SWAP L     ", "SWAP [HL]  ", "SWAP A     ", // 3x
    "SRL B      ", "SRL C      ", "SRL D      ", "SRL E      ", "SRL H      ", "SRL L      ", "SRL [HL]   ", "SRL A      ",
    "BIT 0,B    ", "BIT 0,C    ", "BIT 0,D    ", "BIT 0,E    ", "BIT 0,H    ", "BIT 0,L    ", "BIT 0,[HL] ", "BIT 0,A    ", // 4x
    "BIT 1,B    ", "BIT 1,C    ", "BIT 1,D    ", "BIT 1,E    ", "BIT 1,H    ", "BIT 1,L    ", "BIT 1,[HL] ", "BIT 1,A    ",
    "BIT 2,B    ", "BIT 2,C    ", "BIT 2,D    ", "BIT 2,E    ", "BIT 2,H    ", "BIT 2,L    ", "BIT 2,[HL] ", "BIT 2,A    ", // 5x
    "BIT 3,B    ", "BIT 3,C    ", "BIT 3,D    ", "BIT 3,E    ", "BIT 3,H    ", "BIT 3,L    ", "BIT 3,[HL] ", "BIT 3,A    ",
    "BIT 4,B    ", "BIT 4,C    ", "BIT 4,D    ", "BIT 4,E    ", "BIT 4,H    ", "BIT 4,L    ", "BIT 4,[HL] ", "BIT 4,A    ", // 6x
    "BIT 5,B    ", "BIT 5,C    ", "BIT 5,D    ", "BIT 5,E    ", "BIT 5,H    ", "BIT 5,L    ", "BIT 5,[HL] ", "BIT 5,A    ",
    "BIT 6,B    ", "BIT 6,C    ", "BIT 6,D    ", "BIT 6,E    ", "BIT 6,H    ", "BIT 6,L    ", "BIT 6,[HL] ", "BIT 6,A    ", // 7x
    "BIT 7,B    ", "BIT 7,C    ", "BIT 7,D    ", "BIT 7,E    ", "BIT 7,H    ", "BIT 7,L    ", "BIT 7,[HL] ", "BIT 7,A    ",
    "RES 0,B    ", "RES 0,C    ", "RES 0,D    ", "RES 0,E    ", "RES 0,H    ", "RES 0,L    ", "RES 0,[HL] ", "RES 0,A    ", // 8x
    "RES 1,B    ", "RES 1,C    ", "RES 1,D    ", "RES 1,E    ", "RES 1,H    ", "RES 1,L    ", "RES 1,[HL] ", "RES 1,A    ",
    "RES 2,B    ", "RES 2,C    ", "RES 2,D    ", "RES 2,E    ", "RES 2,H    ", "RES 2,L    ", "RES 2,[HL] ", "RES 2,A    ", // 9x
    "RES 3,B    ", "RES 3,C    ", "RES 3,D    ", "RES 3,E    ", "RES 3,H    ", "RES 3,L    ", "RES 3,[HL] ", "RES 3,A    ",
    "RES 4,B    ", "RES 4,C    ", "RES 4,D    ", "RES 4,E    ", "RES 4,H    ", "RES 4,L    ", "RES 4,[HL] ", "RES 4,A    ", // Ax
    "RES 5,B    ", "RES 5,C    ", "RES 5,D    ", "RES 5,E    ", "RES 5,H    ", "RES 5,L    ", "RES 5,[HL] ", "RES 5,A    ",
    "RES 6,B    ", "RES 6,C    ", "RES 6,D    ", "RES 6,E    ", "RES 6,H    ", "RES 6,L    ", "RES 6,[HL] ", "RES 6,A    ", // Bx
    "RES 7,B    ", "RES 7,C    ", "RES 7,D    ", "RES 7,E    ", "RES 7,H    ", "RES 7,L    ", "RES 7,[HL] ", "RES 7,A    ",
    "SET 0,B    ", "SET 0,C    ", "SET 0,D    ", "SET 0,E    ", "SET 0,H    ", "SET 0,L    ", "SET 0,[HL] ", "SET 0,A    ", // Cx
    "SET 1,B    ", "SET 1,C    ", "SET 1,D    ", "SET 1,E    ", "SET 1,H    ", "SET 1,L    ", "SET 1,[HL] ", "SET 1,A    ",
    "SET 2,B    ", "SET 2,C    ", "SET 2,D    ", "SET 2,E    ", "SET 2,H    ", "SET 2,L    ", "SET 2,[HL] ", "SET 2,A    ", // Dx
    "SET 3,B    ", "SET 3,C    ", "SET 3,D    ", "SET 3,E    ", "SET 3,H    ", "SET 3,L    ", "SET 3,[HL] ", "SET 3,A    ",
    "SET 4,B    ", "SET 4,C    ", "SET 4,D    ", "SET 4,E    ", "SET 4,H    ", "SET 4,L    ", "SET 4,[HL] ", "SET 4,A    ", // Ex
    "SET 5,B    ", "SET 5,C    ", "SET 5,D    ", "SET 5,E    ", "SET 5,H    ", "SET 5,L    ", "SET 5,[HL] ", "SET 5,A    ",
    "SET 6,B    ", "SET 6,C    ", "SET 6,D    ", "SET 6,E    ", "SET 6,H    ", "SET 6,L    ", "SET 6,[HL] ", "SET 6,A    ", // Fx
    "SET 7,B    ", "SET 7,C    ", "SET 7,D    ", "SET 7,E    ", "SET 7,H    ", "SET 7,L    ", "SET 7,[HL] ", "SET 7,A    ",
};

comptime {
    assert(CBInstructions.len == 256);
    assert(CBInstructionNames.len == 256);
}
