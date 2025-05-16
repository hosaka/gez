const std = @import("std");

const Cpu = @import("./cpu.zig").Cpu;
const Mmu = @import("./memory.zig").Mmu;
const Cart = @import("./cart.zig").Cart;
const mbc = @import("./mbc.zig");

pub const Gameboy = @This();

mmu: Mmu,
cpu: Cpu,
// ppu: ppu.Ppu,
// apu: apu.Apu,
cart: Cart,

pub fn init(self: *Gameboy, allocator: std.mem.Allocator, rom: []u8) !void {
    std.debug.print("Gameboy ROM size {} bytes\n", .{rom.len});
    self.cart = try Cart.init(rom);
    self.mmu = try Mmu.init(allocator, &self.cart);
    self.cpu = try Cpu.init(&self.mmu);
}

pub fn deinit(self: *Gameboy) void {
    self.mmu.deinit();
}

pub fn load(self: *Gameboy) void {
    // todo: load cart
    _ = self;
}

pub fn run(self: *Gameboy) void {
    var boot_rom = mbc.Mbc{ .Boot = mbc.MbcBoot.init() };
    std.mem.swap(mbc.Mbc, &self.mmu.mbc, &boot_rom);

    // note: boot sequence loading the bootrom
    while (self.cpu.reg.pc != 0x0100) {
        _ = self.cpu.tick();
        // self.ppu.tick(cycles);
    }

    std.mem.swap(mbc.Mbc, &self.mmu.mbc, &boot_rom);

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
