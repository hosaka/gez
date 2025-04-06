const std = @import("std");

const cpu = @import("./cpu.zig");
const mem = @import("./memory.zig");
const Cart = @import("./cart.zig").Cart;
const mbc = @import("./mbc.zig");

pub const Gameboy = struct {
    mmu: mem.Mmu,
    cpu: cpu.Cpu,
    // ppu: ppu.Ppu,
    // apu: apu.Apu,
    cart: Cart,

    pub fn init(allocator: std.mem.Allocator, rom: []u8) !Gameboy {
        var new_cart = try Cart.init(rom);
        var mmu = try mem.Mmu.init(allocator, &new_cart);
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

        // note: boot sequence loading the bootrom
        while (self.cpu.reg.pc != 0x0100) {
            _ = self.cpu.tick();
            // self.ppu.tick(cycles);
        }

        self.mmu.mbc = rom_mbc;

        // // setup cpu registers (DMG)
        // self.cpu.reg.write(.AF, 0x01B0);
        // self.cpu.reg.write(.BC, 0x0013);
        // self.cpu.reg.write(.DE, 0x00D8);
        // self.cpu.reg.write(.HL, 0x014D);
        // self.cpu.reg.sp = 0xFFFE;

        // // setup hardware registers (DMG)
        // const io = mem.IO;
        // self.mmu.mem[io.JOYP] = 0xCF;
        // self.mmu.mem[io.SB] = 0x00;
        // self.mmu.mem[io.SC] = 0x7E;

        // note: shouldn't echo memory block be copied on each cpu tick?
        // @memcpy(self.mmu.echo, self.mmu.wram0);

        // todo: run loop and tick cpu
        // while (true) {
        //     const ticks = self.cpu.tick();
        //     std.debug.print("Ticks {}\n", .{ticks});
        //     // self.ppu.tick(cycles);
        // }
    }
};
