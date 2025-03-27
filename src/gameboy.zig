const std = @import("std");

const cpu = @import("./cpu.zig");
const memory = @import("./memory.zig");
const cart = @import("./cart.zig");

pub const Gameboy = struct {
    mmu: memory.Mmu,
    cpu: cpu.Cpu,
    // ppu: ppu.Ppu,
    // apu: apu.Apu,
    cart: cart.Cart,

    pub fn init(allocator: std.mem.Allocator, rom: []u8) !Gameboy {
        var mmu = try memory.Mmu.init(allocator);
        return Gameboy{
            .mmu = mmu,
            .cpu = try cpu.Cpu.init(&mmu),
            .cart = try cart.Cart.init(rom),
        };
    }

    pub fn deinit(self: *Gameboy) void {
        self.mmu.deinit();
    }

    pub fn load() void {
        // todo: load cart
    }

    pub fn run(self: *Gameboy) void {
        while (self.cpu.reg.pc != 0x0100) {
            // todo: boot sequence loading the bootrom
        }

        return;

        // cpu registers
        // self.cpu.reg.af.set(0x01B0);
        // self.cpu.reg.bc.set(0x0013);
        // self.cpu.reg.de.set(0x00D8);
        // self.cpu.reg.hl.set(0x014D);
        // self.cpu.reg.sp.set(0xFFFE);
        //
        // // hardware registers
        // self.mmu.mem[0xFF05] = 0x00; // TIMA
        //
        // // note: shouldn't echo memory block be copied on each cpu tick?
        // // @memcpy(self.mmu.echo, self.mmu.wram0);
        //
        // // todo: run loop and tick cpu
        // while (true) {
        //     const ticks = self.cpu.tick();
        //     std.debug.print("Ticks {}\n", .{ticks});
        //     // self.ppu.tick(cycles);
        // }
    }
};
