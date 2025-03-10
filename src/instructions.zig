const std = @import("std");
const Cpu = @import("./cpu.zig").Cpu;

pub const OPCODE = [_]u2{
    0,
};

pub fn operation(cpu: *Cpu, opcode: u8) void {
    return switch (opcode) {
        0x00 => {}, // NOP
        0x01 => {
            cpu.registers.bc.set(0x00);
        },
    };
}
