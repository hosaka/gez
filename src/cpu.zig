const std = @import("std");
const testing = std.testing;
const assert = std.debug.assert;

const memory = @import("./memory.zig");

pub const clock_speed = 4194304; // 4.194304Mhz

pub const Reg = enum(u8) { AF, DE, BC, HL, SP, PC, A, F, B, C, D, E, H, L };

pub const Register = packed union {
    full: u16,
    half: packed struct {
        hi: u8,
        lo: u8,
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
            else => unreachable,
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
            else => unreachable,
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

// test "Register" {
//     var reg = Register.init(0xFFFF);
//     try testing.expectEqual(0xFFFF, reg.get());
//
//     reg.set(0xFF11);
//     try testing.expectEqual(0xFF11, reg.get());
//     try testing.expectEqual(0xFF, reg.hi());
//     try testing.expectEqual(0x11, reg.lo());
//
//     reg.setHi(0x11);
//     reg.setLo(0xFF);
//     try testing.expectEqual(0x11, reg.hi());
//     try testing.expectEqual(0xFF, reg.lo());
// }

pub const Flags = packed struct(u4) {
    carry: bool = false,
    half_carry: bool = false,
    sub: bool = false,
    zero: bool = false,
};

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
        std.debug.print("Tick with pc {}\n", .{self.reg.pc});
        // todo: check interrupts

        // fetch
        const opcode: u8 = self.read8(self.reg.pc);
        self.reg.pc +%= 1;
        std.debug.print("Read opcode {}\n", .{opcode});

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
};

const Instruction = *const fn (cpu: *Cpu) void;

fn nop(cpu: *Cpu) void {
    // do nothing
    assert(cpu.ticks == 4);
}

// no closures in zig, but we can generate anon struct and return a function
// see https://github.com/ziglang/zig/blob/master/lib/std/hash_map.zig
fn ld16(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            cpu.reg.write(reg, cpu.read16(cpu.reg.pc));
            cpu.reg.pc += 2;
            assert(cpu.ticks == 12);
        }
    }.exec;
}

fn ldXa(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            cpu.write8(cpu.reg.read(reg), cpu.reg.af.half.hi);
            assert(cpu.ticks == 8);
        }
    }.exec;
}

fn inc16(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            cpu.reg.write(reg, cpu.reg.read(reg) +% 1);
            cpu.cycle();
            assert(cpu.ticks == 8);
        }
    }.exec;
}

fn inc8(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            _ = reg;
            // todo: impl & flags
            // cpu.reg.setHi(reg, cpu.reg.hi(reg) +% 1);
            assert(cpu.ticks == 4);
        }
    }.exec;
}

fn dec8(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            _ = reg;
            // todo: impl & flags
            // cpu.reg.setHi(reg, cpu.reg.hi(reg) -% 1);
            assert(cpu.ticks == 4);
        }
    }.exec;
}

fn ld8(comptime reg: Reg) Instruction {
    return struct {
        fn exec(cpu: *Cpu) void {
            _ = reg;
            // todo:
            // cpu.reg.setHi(reg, cpu.read8(cpu.reg.pc));
            cpu.reg.pc += 1;
            assert(cpu.ticks == 8);
        }
    }.exec;
}

fn rlca(cpu: *Cpu) void {
    _ = cpu;
}

// // https://gbdev.io/gb-opcodes/optables/
const Instructions = [_]Instruction{
    // x0, x1, x2, x3, x4, x5, x6, x7, x8, x9, xA, xB, xC, xD, xE, xF
    nop, ld16(.BC), ldXa(.BC), inc16(.BC), inc8(.B), dec8(.B), ld8(.B), rlca, // 0x
};

const Condition = enum {
    nz,
    z,
    nc,
    c,

    pub fn decode(value: u2) Condition {
        return switch (value) {
            0 => Condition.nz,
            1 => Condition.z,
            2 => Condition.nc,
            3 => Condition.c,
        };
    }
};
