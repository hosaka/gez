const std = @import("std");
const testing = std.testing;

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
        self.value = @as(u16, value) | (@as(u16, value) & 0xFF00);
        self.masked();
    }

    pub fn hi(self: *Register) u8 {
        return @intCast(self.value << 8);
    }

    pub fn setHi(self: *Register, value: u8) void {
        self.value = @as(u16, value) << 8 | (@as(u16, value) & 0x00FF);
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

    pub fn init() Registers {
        return Registers{
            .af = Register.init(0x00),
            .bc = Register.init(0x00),
            .de = Register.init(0x00),
            .hl = Register.init(0x00),
        };
    }
};

test "Register" {
    var reg = Register.init(0xFF11);
    try testing.expectEqual(reg.hi(), 0xFF);
    try testing.expectEqual(reg.lo(), 0x11);
    reg.setHi(0x11);
    reg.setLo(0xFF);
    try testing.expectEqual(reg.hi(), 0x11);
    try testing.expectEqual(reg.lo(), 0xFF);
}

pub const clock_speed = 4194304; // 4.194304Mhz

pub const Cpu = struct {
    // general purpose registers
    registers: Registers,

    // stack pointer
    sp: u16,
    // program counter
    pc: u16,

    mmu: *memory.Mmu,

    pub fn init(mmu: *memory.Mmu) !Cpu {
        return Cpu{
            .registers = Registers.init(),
            .sp = 0x00,
            .pc = 0x00,
            .mmu = mmu,
        };
    }

    pub fn tick(self: *Cpu) void {
        std.debug.print("Tick with pc {}\n", .{self.pc});
        const opcode: u8 = self.mmu.read(self.pc);
        std.debug.print("Read opcode {}\n", .{opcode});
    }
};
