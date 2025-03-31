const std = @import("std");
const testing = std.testing;
const assert = std.debug.assert;

const memory = @import("./memory.zig");

pub const Register = struct {
    value: u16,

    // only used for af register where the lower bits of F cannot be set
    mask: u16,

    pub fn init(value: u16) Register {
        return Register{
            .value = value,
            .mask = 0x00,
        };
    }

    pub fn get(self: *Register) u16 {
        return self.value;
    }

    pub fn set(self: *Register, value: u16) void {
        self.value = value;
        self.masked();
    }

    pub fn lo(self: *Register) u8 {
        return @intCast(self.value & 0x00FF);
    }

    pub fn setLo(self: *Register, value: u8) void {
        self.value = (self.value & 0xFF00) | value;
        self.masked();
    }

    pub fn hi(self: *Register) u8 {
        return @intCast(self.value >> 8);
    }

    pub fn setHi(self: *Register, value: u8) void {
        self.value = (@as(u16, value) << 8) | (@as(u16, value) & 0x00FF);
    }

    fn masked(self: *Register) void {
        if (self.mask != 0) {
            self.value &= self.mask;
        }
    }
};

pub const Registers = struct {
    af: Register, // accumulator & flags
    bc: Register,
    de: Register,
    hl: Register,

    // stack pointer
    sp: u16,
    // program counter
    pc: u16,

    pub fn init() Registers {
        return Registers{
            .af = Register.init(0x0),
            .bc = Register.init(0x0),
            .de = Register.init(0x0),
            .hl = Register.init(0x0),
            .sp = 0x00,
            .pc = 0x00,
        };
    }
};

test "Register" {
    var reg = Register.init(0xFFFF);
    try testing.expectEqual(0xFFFF, reg.get());

    reg.set(0xFF11);
    try testing.expectEqual(0xFF11, reg.get());
    try testing.expectEqual(0xFF, reg.hi());
    try testing.expectEqual(0x11, reg.lo());

    reg.setHi(0x11);
    reg.setLo(0xFF);
    try testing.expectEqual(0x11, reg.hi());
    try testing.expectEqual(0xFF, reg.lo());
}

pub const clock_speed = 4194304; // 4.194304Mhz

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
        self.execute(instruction);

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

    // https://gbdev.io/gb-opcodes/optables/
    fn execute(self: *Cpu, instruction: Instruction) void {
        return switch (instruction) {
            .NOP => {
                // do nothing
                assert(self.ticks == 4);
            },
            .LD_BC_n16 => {
                self.reg.bc.set(self.read16(self.reg.pc));
                self.reg.pc += 2;
                assert(self.ticks == 12);
            },
            .LD_BC_A => {
                self.write8(self.reg.bc.get(), self.reg.af.hi());
                assert(self.ticks == 8);
            },
            .INC_BC => {
                self.reg.bc.set(self.reg.bc.get() +% 1);
                self.cycle();
                assert(self.ticks == 8);
            },
            .INC_B => {
                self.reg.bc.setHi(self.reg.bc.hi() +% 1);
                // todo: flags
                assert(self.ticks == 4);
            },
            .DEC_B => {
                self.reg.bc.setHi(self.reg.bc.hi() -% 1);
                // todo: flags
                assert(self.ticks == 4);
            },
            // todo: implement the rest of the instructions
            else => unreachable,
        };
    }
};

const Inst = fn (cpu: *Cpu) void;

fn ld16(comptime reg: u16) Inst {
    _ = reg;
    return fn (cpu: *Cpu) void{};
}

const Instruction = union(enum) {
    // 0x
    NOP,
    LD_BC_n16,
    LD_BC_A,
    INC_BC,
    INC_B,
    DEC_B,
    LD_B_n8,
    RLCA,
    LD_a16_SP,
    ADD_HL_BC,
    LD_A_BC,
    DEC_BC,
    INC_C,
    DEC_C,
    LD_C_n8,
    RRCA,
    // 1x
    STOP_n8,
    LD_DE_n16,
    LD_DE_A,
    INC_DE,
    INC_D,
    DEC_D,
    LD_D_n8,
    RLA,
    JR_e8,
    ADD_HL_DE,
    LD_A_DE,
    DEC_DE,
    INC_E,
    DEC_E,
    LD_E_n8,
    RRA,
    // 2x
    JR_NZ_e8,
    LD_HL_n16,
    LD_HLI_A,
    INC_HL,
    INC_H,
    DEC_H,
    LD_H_n8,
    DAA,
    JR_Z_e8,
    ADD_HL_HL,
    LD_A_HLI,
    DEC_HL,
    INC_L,
    DEC_L,
    LD_L_n8,
    CPL,
    // 3x
    JR_NC_e8,
    LD_SP_n16,
    LD_HLD_A,
    INC_SP,
    INC_HL,
    DEC_HL,
    LD_HL_n8,
    SCF,
    JR_C_e8,
    ADD_HL_SP,
    LD_A_HLD,
    DEC_SP,
    INC_A,
    DEC_A,
    LD_A_n8,
    CCF,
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

const Instructions = [256]Instruction{
    // x0, x1, x2, x3, x4, x5, x6, x7, x8, x9, xA, xB, xC, xD, xE, xF
    .NOP,       .LD_BC_n16, .LD_BC_A, .INC_BC, .INC_B, .DEC_B, .LD_B_n8, .RLCA, // 0x
    .LD_a16_SP, .ADD_HL_BC, .LD_A_BC, .DEC_BC, .INC_C, .DEC_C, .LD_C_n8, .RRCA,
    .STOP_n8, .LD_DE_n16, .LD_DE_A, .INC_DE, .INC_D, .DEC_D, .LD_D_n8, .RLA, // 1x
    .JR_e8,   .ADD_HL_DE, .LD_A_DE, .DEC_DE, .INC_E, .DEC_E, .LD_E_n8, .RRA,
    .JR_NZ_e8, .LD_HL_n16, .LD_HLI_A, .INC_HL, .INC_H, .DEC_H, .LD_H_n8, .DAA, // 2x
    .JR_Z_e8,  .ADD_HL_HL, .LD_A_HLI, .DEC_HL, .INC_L, .DEC_L, .LD_L_n8, .CPL,
};
