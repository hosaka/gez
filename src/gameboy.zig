const std = @import("std");

const cpu = @import("./cpu.zig");
const memory = @import("./memory.zig");
const cart = @import("./cart.zig");

pub const Gameboy = struct {
    // mem: []u8,

    mmu: memory.Mmu,

    cpu: cpu.Cpu,
    // ppu: ppu.Ppu,
    // apu: apu.Apu,
    cart: cart.Cart,

    pub fn init(allocator: std.mem.Allocator) !Gameboy {
        var buf: [4]u8 = undefined;
        var mmu = try memory.Mmu.init(allocator);
        return Gameboy{
            .mmu = mmu,
            .cpu = try cpu.Cpu.init(&mmu),
            .cart = try cart.Cart.init(&buf),
        };
    }

    pub fn deinit(self: *Gameboy) void {
        self.mmu.deinit();
    }

    pub fn load() void {
        // todo: load cart
    }

    pub fn run() void {
        // todo: tick cpu
    }
};
