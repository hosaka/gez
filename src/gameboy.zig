const std = @import("std");

const cpu = @import("./cpu.zig");
const memory = @import("./memory.zig");
const Cart = @import("./cart.zig").Cart;
const mbc = @import("./mbc.zig");

pub const Gameboy = struct {
    mmu: memory.Mmu,
    cpu: cpu.Cpu,
    // ppu: ppu.Ppu,
    // apu: apu.Apu,
    cart: Cart,

    pub fn init(allocator: std.mem.Allocator, rom: []u8) !Gameboy {
        var new_cart = try Cart.init(rom);
        var mmu = try memory.Mmu.init(allocator, &new_cart);
        return Gameboy{
            .mmu = mmu,
            .cpu = try cpu.Cpu.init(&mmu),
            .cart = new_cart,
        };
    }

    pub fn deinit(self: *Gameboy) void {
        self.mmu.deinit();
    }

    pub fn load() void {
        // todo: load cart
    }

    pub fn run(self: *Gameboy) void {
        const rom_mbc = self.mmu.mbc;
        self.mmu.mbc = mbc.Mbc{ .Boot = mbc.MbcBoot.init() };

        // todo: boot sequence loading the bootrom
        while (self.cpu.reg.pc != 0x0100) {
            _ = self.cpu.tick();
            // self.ppu.tick(cycles);
        }

        self.mmu.mbc = rom_mbc;

        // cpu registers
        // self.cpu.reg.write(.AF, 0x01B0);
        // self.cpu.reg.write(.BC, 0x0013);
        // self.cpu.reg.write(.DE, 0x00D8);
        // self.cpu.reg.write(.HL, 0x014D);
        // self.cpu.reg.sp = 0xFFFE;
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
