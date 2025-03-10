const std = @import("std");
const cart = @import("./cart.zig");

pub const Register = struct {
    value: u16,

    pub fn init(value: u16) Register {
        return Register{
            .value = value,
        };
    }

    pub fn get(self: *Register) u16 {
        return self.value;
    }

    pub fn set(self: *Register, value: u16) void {
        self.value = value;
    }
};

pub const Registers = struct {
    // accumulator & flags
    af: Register,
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

pub const Memory = struct {
    // we have an 8 bit processor with a 16 bit bus
    // for a total of 0xffff of 65,536 bits
    const memsize = 0xffff;

    allocator: std.mem.Allocator,
    memory: []u8,

    pub fn init(allocator: std.mem.Allocator) !Memory {
        const block = try allocator.alloc(u8, memsize);
        var m = Memory{
            .allocator = allocator,
            .memory = block,
        };

        m.memory[0x04] = 0x1e;

        return m;
    }
};

pub const clock_speed = 4194304; // Mhz

pub const Cpu = struct {
    registers: Registers,

    // stack pointer
    sp: u16,
    // program counter
    pc: u16,

    memory: Memory,

    cart: cart.Cart,

    pub fn init(allocator: std.mem.Allocator) !Cpu {
        var cpu = Cpu{
            .registers = Registers,
            .sp = 0x00,
            .pc = 0x00,
            .memory = try Memory.init(allocator),
            .cart = try cart.Cart.init(allocator),
        };
        return cpu;
    }

    pub fn tick(self: *Cpu) void {
        std.debug.print("Tick with pc {}\n", .{self.pc});
        const opcode: u8 = self.memory.read(self.pc);
        std.debug.print("Read opcode {}\n", .{opcode});
    }
};
