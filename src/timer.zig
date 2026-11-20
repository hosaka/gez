const std = @import("std");

const Mmu = @import("./memory.zig").Mmu;
const IO = @import("./memory.zig").IO;
const IRQ = @import("./memory.zig").IRQ;

/// https://gbdev.io/pandocs/Timer_and_Divider_Registers.html
/// https://gbdev.io/pandocs/Timer_Obscure_Behaviour.html
pub const Timer = @This();

const TAC_ENABLE: u8 = 1 << 2;

mmu: *Mmu,

pub fn init(mmu: *Mmu) !Timer {
    return Timer{ .mmu = mmu };
}

pub fn tick(self: *Timer, cpu_ticks: usize) void {
    for (0..cpu_ticks) |_| {
        // DIV is just the upper 8 bits of this internal counter, which ticks every T-cycle
        const old = self.mmu.div_counter;
        const new = old +% 1;
        self.mmu.div_counter = new;

        const tac = self.mmu.mem[IO.TAC];
        if (tac & TAC_ENABLE == 0) continue;

        // TIMA increments on the falling edge of one of the counter bits
        const bit: u16 = switch (@as(u2, @truncate(tac))) {
            0b00 => 1 << 9, // 4096 Hz   (every 1024 T-cycles)
            0b01 => 1 << 3, // 262144 Hz (every 16)
            0b10 => 1 << 5, // 65536 Hz  (every 64)
            0b11 => 1 << 7, // 16384 Hz  (every 256)
        };
        if ((old & bit) != 0 and (new & bit) == 0) {
            const tima = self.mmu.mem[IO.TIMA];
            if (tima == 0xFF) {
                // overflow: reload from TMA and request the timer interrupt
                self.mmu.mem[IO.TIMA] = self.mmu.mem[IO.TMA];
                self.mmu.mem[IO.IF] |= IRQ.TIMER;
            } else {
                self.mmu.mem[IO.TIMA] = tima + 1;
            }
        }
    }
}
