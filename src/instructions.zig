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
    const old = cpu.reg.read(.HL);
    const new = cpu.read8(old) +% 1;
    cpu.write8(old, new);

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
    const old = cpu.reg.read(.HL);
    const new = cpu.read8(old) -% 1;
    cpu.write8(old, new);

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
    if ((old & 0xF) + (val & 0xF) > 0xF) {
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

    var flags = cpu.reg.read(.F);
    flags = FlagN;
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
    var flags = cpu.reg.read(.F);

    const carry = @intFromBool((flags & FlagC) != 0);
    const result = old - @as(u16, val) - @as(u16, carry);
    const new = @as(u8, @truncate(result));
    cpu.reg.write(.A, new);

    flags = FlagN;
    if (new == 0) {
        flags |= FlagZ;
    }
    if ((old & 0x0F) < ((val & 0x0F) + carry)) {
        flags |= FlagH;
    }
    if (old < (val + carry)) {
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
    const result = old - @as(u16, val);
    const new = @as(u8, @truncate(result));

    flags = FlagN;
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

const callnz = call_cc(FlagZ, false);
const callnc = call_cc(FlagC, false);
const callz = call_cc(FlagZ, true);
const callc = call_cc(FlagC, true);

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

// https://gbdev.io/gb-opcodes/optables/
pub const Instructions = [_]Instruction{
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
    retc,  reti,     jpc,  illegal, callc,  illegal,   sbca8, rst(24),
    ldh8a,  pop(.HL), ldhca, illegal, illegal, push(.HL), anda8, rst(32), // Ex
    addsp8, jphl,     ld16a, illegal, illegal, illegal,   xora8, rst(40),
    ldha8,   pop(.AF), ldhac, di, illegal, push(.AF), ora8, rst(48), // Fx
    ldhlsp8, ldsphl,   lda16, ei, illegal, illegal,   cpa8, rst(56),
};

comptime {
    assert(Instructions.len == 256);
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

comptime {
    assert(CBInstructions.len == 256);
}
