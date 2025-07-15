const std = @import("std");

const Cart = @import("./cart.zig").Cart;
const Cpu = @import("./cpu.zig").Cpu;
const IO = @import("./memory.zig").IO;
const Mmu = @import("./memory.zig").Mmu;
const Ppu = @import("./ppu.zig").Ppu;

pub const Gameboy = @This();

cart: Cart,
mmu: Mmu,
cpu: Cpu,
ppu: Ppu,
// apu: apu.Apu,

pub fn init(self: *Gameboy, allocator: std.mem.Allocator, rom: []u8) !void {
    self.cart = try Cart.init(rom);
    self.mmu = try Mmu.init(allocator, &self.cart);
    self.cpu = try Cpu.init(&self.mmu);
    self.ppu = try Ppu.init(&self.mmu);
}

pub fn deinit(self: *Gameboy) void {
    self.mmu.deinit();
}

pub fn load(self: *Gameboy) void {
    // todo: load cart
    _ = self;
}

pub fn run(self: *Gameboy) void {
    self.cart.dump();

    // todo: this should be done by the PPU
    // pretend that we've ran enough frames so the bootrom can continue past 0x068
    // self.mmu.mem[IO.LY] = 0x90;

    while (true) {
        self.tick();
        // if (self.cpu.reg.pc == 0x0100) {
        //     std.debug.print("CPU PC: {x}\n", .{self.cpu.reg.pc});
        //     break;
        // }
    }

    // state of the registers if not using bootrom

    // setup cpu registers (DMG)
    // self.cpu.reg.write(.AF, 0x01B0);
    // self.cpu.reg.write(.BC, 0x0013);
    // self.cpu.reg.write(.DE, 0x00D8);
    // self.cpu.reg.write(.HL, 0x014D);
    // self.cpu.reg.write(.PC, 0x0100);
    // self.cpu.reg.write(.SP, 0xFFFE);

    // setup hardware registers (DMG)
    // self.mmu.mem[IO.P1] = 0xCF;
    // self.mmu.mem[IO.SB] = 0x00;
    // self.mmu.mem[IO.SC] = 0x7E;
    // self.mmu.mem[IO.DIV] = 0xAB;
    // self.mmu.mem[IO.TIMA] = 0x00;
    // self.mmu.mem[IO.TMA] = 0x00;
    // self.mmu.mem[IO.TAC] = 0xF8;
    // self.mmu.mem[IO.IF] = 0xE1;
    // self.mmu.mem[IO.NR10] = 0x80;
    // self.mmu.mem[IO.NR11] = 0xBF;
    // self.mmu.mem[IO.NR12] = 0xF3;
    // self.mmu.mem[IO.NR13] = 0xFF;
    // self.mmu.mem[IO.NR14] = 0xBF;
    // self.mmu.mem[IO.NR21] = 0x3F;
    // self.mmu.mem[IO.NR22] = 0x00;
    // self.mmu.mem[IO.NR23] = 0xFF;
    // self.mmu.mem[IO.NR24] = 0xBF;
    // self.mmu.mem[IO.NR30] = 0x7F;
    // self.mmu.mem[IO.NR31] = 0xFF;
    // self.mmu.mem[IO.NR32] = 0x9F;
    // self.mmu.mem[IO.NR33] = 0xFF;
    // self.mmu.mem[IO.NR34] = 0xBF;
    // self.mmu.mem[IO.NR41] = 0xFF;
    // self.mmu.mem[IO.NR42] = 0x00;
    // self.mmu.mem[IO.NR43] = 0x00;
    // self.mmu.mem[IO.NR44] = 0xBF;
    // self.mmu.mem[IO.NR50] = 0x77;
    // self.mmu.mem[IO.NR51] = 0xF3;
    // self.mmu.mem[IO.NR52] = 0xF1;
    // self.mmu.mem[IO.LCDC] = 0x91;
    // self.mmu.mem[IO.STAT] = 0x85;
    // self.mmu.mem[IO.SCY] = 0x00;
    // self.mmu.mem[IO.SCX] = 0x00;
    // self.mmu.mem[IO.LY] = 0x00;
    // self.mmu.mem[IO.LYC] = 0x00;
    // self.mmu.mem[IO.DMA] = 0xFF;
    // self.mmu.mem[IO.BGP] = 0xFC;
    // // self.mmu.mem[IO.OBP0] = 0xFF;
    // // self.mmu.mem[IO.OBP1] = 0xFF;
    // self.mmu.mem[IO.WY] = 0x00;
    // self.mmu.mem[IO.WX] = 0x00;
    // self.mmu.mem[IO.IE] = 0x00;

pub fn tick(self: *Gameboy) void {
    const cpu_ticks = self.cpu.tick();
    self.ppu.tick(cpu_ticks);
}
