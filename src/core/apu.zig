//! The APU: two pulse channels, a wave channel and a noise channel, each through its own DAC, mixed
//! into the left and right outputs.
//! https://gbdev.io/pandocs/Audio.html
//! https://gbdev.io/pandocs/Audio_details.html
//! The quirks are from blargg's notes: https://gbdev.gg8.se/wiki/articles/Gameboy_sound_hardware

const std = @import("std");

const IO = @import("./memory.zig").IO;

pub const Apu = @This();

/// The left and right outputs over one sample at the frontend's sample rate. All 4 channels at
/// full volume swing between -1 and 1.
pub const Frame = extern struct { left: f32 = 0, right: f32 = 0 };

/// How many frames are kept until the frontend takes them
pub const MaxFrames = 8192;

const MCyclesPerSecond = 1 << 20;

/// The 4 duty cycles, 12.5%, 25%, 50% and 75%, a bit for each step from the left
const Duties = [4]u8{ 0b00000001, 0b10000001, 0b10000111, 0b01111110 };

/// The APU's part of IO, in address order
/// https://gbdev.io/pandocs/Audio_Registers.html
pub const Area = enum {
    /// NR10-NR51, the channels' and the mixer's
    registers,
    /// NR52, the power switch and which channels are on
    control,
    /// nothing, it reads as 0xFF
    unused,
    /// CH3's 32 samples, 2 to a byte
    wave_ram,

    pub fn range(self: Area) struct { u16, u16 } {
        return switch (self) {
            .registers => .{ IO.NR10, IO.NR51 },
            .control => .{ IO.NR52, IO.NR52 },
            .unused => .{ 0xFF27, 0xFF2F },
            .wave_ram => .{ IO.WAVE_RAM, IO.WAVE_RAM_END },
        };
    }

    pub fn of(addr: u16) Area {
        inline for (comptime std.enums.values(Area)) |area| {
            const last = comptime area.range()[1];
            if (addr <= last) return area;
        }
        unreachable;
    }

    pub fn size(self: Area) usize {
        const first, const last = self.range();
        return @as(usize, last) - first + 1;
    }

    // they follow on from each other with no gaps
    comptime {
        var next: usize = Area.registers.range()[0];
        for (std.enums.values(Area)) |area| {
            const first, const last = area.range();
            std.debug.assert(first == next and last >= first);
            next = @as(usize, last) + 1;
        }
    }
};

/// What a DMG's wave RAM powers on with, it's different on each console
const PowerOnWave = [Area.wave_ram.size()]u8{ 0x84, 0x40, 0x43, 0xAA, 0x2D, 0x78, 0x92, 0x3C, 0x60, 0x59, 0x59, 0xB0, 0x34, 0xB8, 0x2E, 0xDA };

/// How many 2 MHz clocks after a trigger CH3's timer starts counting
const WaveTriggerDelay = 3;

regs: [Area.registers.size()]u8 = @splat(0), // NR10-NR51 as last written
powered: bool = false, // NR52 bit 7
wave_ram: [Area.wave_ram.size()]u8 = PowerOnWave,
frame_step: u3 = 0, // the next step of DIV-APU's 8
div_bit: bool = false, // DIV's bit 4, as of the last M-cycle

ch1: Pulse = .{},
sweep: Sweep = .{},
ch2: Pulse = .{},
ch3: Wave = .{},
ch4: Noise = .{},

sample_rate: u32 = 0, // the frontend's, 0 when nothing's listening
sample_phase: u32 = 0, // into the next sample, counting `sample_rate` each M-cycle
sum: Frame = .{}, // the outputs added up over the M-cycles of the next sample
sum_cycles: u32 = 0,
capacitor: Frame = .{}, // the high-pass filter's
charge: f32 = 0, // how much of the capacitor's charge is left after a sample
samples: [MaxFrames]Frame = undefined,
sample_count: usize = 0,

/// CH1 and CH2
const Pulse = struct {
    on: bool = false,
    length: u16 = 0, // 256 Hz steps till the length timer switches the channel off
    length_enabled: bool = false,
    envelope: Envelope = .{},
    timer: u16 = 0, // M-cycles till the next duty step
    duty_step: u3 = 0,
};

/// CH1's period sweep
const Sweep = struct {
    shadow: u16 = 0, // the period it works from
    timer: u4 = 0, // 128 Hz steps till its next
    enabled: bool = false,
    subtracted: bool = false, // it's worked out a lower period since the trigger
};

/// CH3
const Wave = struct {
    on: bool = false,
    length: u16 = 0,
    length_enabled: bool = false,
    timer: u16 = 0, // 2 MHz clocks till the next sample
    position: u5 = 0, // the sample it's on
    sample: u4 = 0, // the last one it read
    read_clock: ?u1 = null, // which of this M-cycle's two clocks it read wave RAM in
};

/// CH4
const Noise = struct {
    on: bool = false,
    length: u16 = 0,
    length_enabled: bool = false,
    envelope: Envelope = .{},
    timer: u32 = 0, // M-cycles till the LFSR's next clocked
    lfsr: u16 = 0,
};

const Envelope = struct {
    volume: u4 = 0,
    up: bool = false,
    pace: u3 = 0, // 64 Hz steps between volume changes, 0 for none
    timer: u4 = 0,

    /// It's set up from NRx2 at the trigger, writes after that don't change it
    fn trigger(self: *Envelope, nrx2: u8, frame_step: u3) void {
        self.volume = @intCast(nrx2 >> 4);
        self.up = nrx2 & 0x08 != 0;
        self.pace = @intCast(nrx2 & 0x07);
        self.timer = self.pace;
        // triggered just before an envelope step, that step doesn't count
        if (frame_step == 7) self.timer += 1;
    }

    fn clock(self: *Envelope) void {
        if (self.pace == 0) return;
        self.timer -= 1;
        if (self.timer > 0) return;
        self.timer = self.pace;
        if (self.up and self.volume < 15) self.volume += 1;
        if (!self.up and self.volume > 0) self.volume -= 1;
    }
};

/// Back to how it powers on, keeping the frontend's sample rate
pub fn reset(self: *Apu) void {
    const rate = self.sample_rate;
    self.* = .{};
    self.setSampleRate(rate);
}

/// What the DMG's bootrom leaves behind: its chime on CH1, faded out by the time it hands over
pub fn setup(self: *Apu) void {
    self.write(IO.NR52, 0x80);
    self.write(IO.NR11, 0x80);
    self.write(IO.NR12, 0xF3);
    self.write(IO.NR51, 0xF3);
    self.write(IO.NR50, 0x77);
    self.write(IO.NR13, 0xC1);
    self.write(IO.NR14, 0x87);
    // where the chime's got to, and DIV-APU with it
    self.frame_step = 1;
    self.ch1.envelope.volume = 0;
    self.ch1.envelope.timer = 1;
    self.ch1.timer = 6;
    self.ch1.duty_step = 2;
    self.sweep.timer = 5;
}

/// Frames come out at `rate`, 0 for none. It's below the 1 MHz the channels change at.
pub fn setSampleRate(self: *Apu, rate: u32) void {
    std.debug.assert(rate < MCyclesPerSecond);
    self.sample_rate = rate;
    // the capacitor keeps 0.999958 of its charge each T-cycle
    if (rate > 0) self.charge = @floatCast(std.math.pow(f64, 0.999958, 4 * MCyclesPerSecond / @as(f64, @floatFromInt(rate))));
}

/// One M-cycle. `div_counter` is the timer's counter, DIV is its top byte.
pub fn tick(self: *Apu, div_counter: u16) void {
    self.clockDiv(div_counter);
    self.ch3.read_clock = null;
    if (self.powered) {
        self.tickPulse(&self.ch1, IO.NR13);
        self.tickPulse(&self.ch2, IO.NR23);
        self.tickWave();
        self.tickNoise();
    }
    if (self.sample_rate > 0) self.mix();
}

/// DIV-APU steps on each falling edge of DIV's bit 4, 512 times a second. Every other step clocks
/// the length timers, every 4th CH1's sweep, and every 8th the envelopes.
pub fn clockDiv(self: *Apu, div_counter: u16) void {
    const bit = div_counter & 0x1000 != 0;
    defer self.div_bit = bit;
    if (!self.div_bit or bit or !self.powered) return;

    const step = self.frame_step;
    self.frame_step +%= 1;
    if (step % 2 == 0) {
        clockLength(&self.ch1);
        clockLength(&self.ch2);
        clockLength(&self.ch3);
        clockLength(&self.ch4);
    }
    if (step == 2 or step == 6) self.clockSweep();
    if (step == 7) {
        self.ch1.envelope.clock();
        self.ch2.envelope.clock();
        self.ch4.envelope.clock();
    }
}

fn clockLength(ch: anytype) void {
    if (!ch.length_enabled or ch.length == 0) return;
    ch.length -= 1;
    if (ch.length == 0) ch.on = false;
}

/// The pulse channels' timers count up from the period to 2047, once an M-cycle
fn tickPulse(self: *Apu, ch: *Pulse, nrx3: u16) void {
    if (!ch.on) return;
    ch.timer -= 1;
    if (ch.timer > 0) return;
    ch.timer = 2048 - self.period(nrx3);
    ch.duty_step +%= 1;
}

/// CH3's timer counts at 2 MHz, twice an M-cycle, and each time it's done the next sample's read
fn tickWave(self: *Apu) void {
    const ch = &self.ch3;
    if (!ch.on) return;
    for (0..2) |clock| {
        ch.timer -= 1;
        if (ch.timer > 0) continue;
        ch.timer = 2048 - self.period(IO.NR33);
        ch.position +%= 1;
        const byte = self.wave_ram[ch.position / 2];
        ch.sample = @intCast(if (ch.position % 2 == 0) byte >> 4 else byte & 0x0F);
        ch.read_clock = @intCast(clock);
    }
}

/// The LFSR's clocked at 262144 Hz / (divider × 2^shift), and with a shift of 14 or 15 it isn't
fn tickNoise(self: *Apu) void {
    const ch = &self.ch4;
    const nr43 = self.reg(IO.NR43);
    if (!ch.on or nr43 >> 4 >= 14) return;
    ch.timer -= 1;
    if (ch.timer > 0) return;
    ch.timer = noisePeriod(nr43);
    // bit 15 gets whether bits 0 and 1 are the same, and so does bit 7 in 7-bit mode, then it shifts
    const same = ~(ch.lfsr ^ ch.lfsr >> 1) & 1;
    ch.lfsr = (ch.lfsr & 0x7FFF) | same << 15;
    if (nr43 & 0x08 != 0) ch.lfsr = (ch.lfsr & ~@as(u16, 0x80)) | same << 7;
    ch.lfsr >>= 1;
}

/// M-cycles between LFSR clocks, with a divider of 0 counting as 0.5
fn noisePeriod(nr43: u8) u32 {
    const divider: u32 = nr43 & 0x07;
    const base = if (divider == 0) 2 else divider * 4;
    return base << @intCast(nr43 >> 4);
}

fn clockSweep(self: *Apu) void {
    self.sweep.timer -|= 1;
    if (self.sweep.timer > 0) return;
    const nr10 = self.reg(IO.NR10);
    self.sweep.timer = sweepPace(nr10);
    if (!self.sweep.enabled or nr10 & 0x70 == 0) return;
    const next = self.nextPeriod();
    if (next <= 0x7FF and nr10 & 0x07 != 0) {
        self.sweep.shadow = next;
        self.regs[IO.NR13 - IO.NR10] = @truncate(next);
        self.regs[IO.NR14 - IO.NR10] = (self.reg(IO.NR14) & 0xF8) | @as(u8, @intCast(next >> 8));
        _ = self.nextPeriod(); // only to see whether the one after overflows
    }
}

/// A pace of 0 counts as 8
fn sweepPace(nr10: u8) u4 {
    const pace: u4 = @intCast(nr10 >> 4 & 0x07);
    return if (pace == 0) 8 else pace;
}

/// The period the sweep goes to next, and CH1's switched off if that's past 0x7FF
fn nextPeriod(self: *Apu) u16 {
    const nr10 = self.reg(IO.NR10);
    const change = self.sweep.shadow >> @intCast(nr10 & 0x07);
    if (nr10 & 0x08 != 0) {
        self.sweep.subtracted = true;
        return self.sweep.shadow - change;
    }
    const next = self.sweep.shadow + change;
    if (next > 0x7FF) self.ch1.on = false;
    return next;
}

fn mix(self: *Apu) void {
    const nr50 = self.reg(IO.NR50);
    const nr51 = self.reg(IO.NR51);
    var left: f32 = 0;
    var right: f32 = 0;
    for (self.levels(), 0..) |level, i| {
        // a DAC turns 0-15 into 1 down to -1, and switched off it's 0
        const analog = if (level) |l| 1 - @as(f32, @floatFromInt(l)) / 7.5 else 0;
        if (nr51 >> @intCast(4 + i) & 1 != 0) left += analog;
        if (nr51 >> @intCast(i) & 1 != 0) right += analog;
    }
    // the master volume never mutes, it's 1 to 8 eighths
    self.sum.left += left * @as(f32, @floatFromInt((nr50 >> 4 & 0x07) + 1)) / 8;
    self.sum.right += right * @as(f32, @floatFromInt((nr50 & 0x07) + 1)) / 8;
    self.sum_cycles += 1;

    self.sample_phase += self.sample_rate;
    if (self.sample_phase < MCyclesPerSecond) return;
    self.sample_phase -= MCyclesPerSecond;

    // a sample's the average of the M-cycles it covers, which keeps out most of what's too high
    // to play at the sample rate
    const cycles: f32 = @floatFromInt(self.sum_cycles);
    const in: Frame = .{ .left = self.sum.left / cycles, .right = self.sum.right / cycles };
    self.sum = .{};
    self.sum_cycles = 0;

    // With a DAC on, a capacitor in the way takes out anything constant over time. With them all
    // off, the outputs are cut off.
    var out: Frame = .{};
    if (self.dacOn(0) or self.dacOn(1) or self.dacOn(2) or self.dacOn(3)) {
        out = .{ .left = in.left - self.capacitor.left, .right = in.right - self.capacitor.right };
        self.capacitor = .{ .left = in.left - out.left * self.charge, .right = in.right - out.right * self.charge };
    }
    if (self.sample_count == MaxFrames) return; // nobody's taking them
    self.samples[self.sample_count] = .{ .left = out.left / 4, .right = out.right / 4 };
    self.sample_count += 1;
}

/// What each channel's putting out, 0-15, or null with its DAC off
fn levels(self: *const Apu) [4]?u4 {
    return .{
        if (self.dacOn(0)) pulseLevel(&self.ch1, self.reg(IO.NR11)) else null,
        if (self.dacOn(1)) pulseLevel(&self.ch2, self.reg(IO.NR21)) else null,
        if (self.dacOn(2)) self.waveLevel() else null,
        if (self.dacOn(3)) self.noiseLevel() else null,
    };
}

fn pulseLevel(ch: *const Pulse, nrx1: u8) u4 {
    const duty = Duties[nrx1 >> 6];
    if (!ch.on or duty >> (7 - @as(u3, ch.duty_step)) & 1 == 0) return 0;
    return ch.envelope.volume;
}

/// The output level shifts the sample down, and at 0 it's all the way
fn waveLevel(self: *const Apu) u4 {
    if (!self.ch3.on) return 0;
    return switch (self.reg(IO.NR32) >> 5 & 0x03) {
        0 => 0,
        1 => self.ch3.sample,
        2 => self.ch3.sample >> 1,
        3 => self.ch3.sample >> 2,
        else => unreachable,
    };
}

/// The LFSR's bit 0 switches the volume on and off
fn noiseLevel(self: *const Apu) u4 {
    if (!self.ch4.on or self.ch4.lfsr & 1 == 0) return 0;
    return self.ch4.envelope.volume;
}

/// Whether channel 1-4's DAC is on: CH3's has a switch, the others' are on unless the top 5 bits of
/// NRx2 are all 0, a volume of 0 going down
fn dacOn(self: *const Apu, channel: u2) bool {
    if (channel == 2) return self.reg(IO.NR30) & 0x80 != 0;
    return self.reg(IO.NR12 + @as(u16, channel) * 5) & 0xF8 != 0;
}

fn reg(self: *const Apu, addr: u16) u8 {
    return self.regs[addr - IO.NR10];
}

/// CH1, CH2 or CH3's period, from NRx3 and the bottom of NRx4
fn period(self: *const Apu, nrx3: u16) u16 {
    return @as(u16, self.reg(nrx3 + 1) & 0x07) << 8 | self.reg(nrx3);
}

/// NR10-NR52 and wave RAM. The bits that read as 1 are left to the MMU.
pub fn read(self: *const Apu, addr: u16) u8 {
    return switch (Area.of(addr)) {
        .registers => self.reg(addr),
        .control => {
            var status: u8 = if (self.powered) 0x80 else 0;
            if (self.ch1.on) status |= 0x01;
            if (self.ch2.on) status |= 0x02;
            if (self.ch3.on) status |= 0x04;
            if (self.ch4.on) status |= 0x08;
            return status;
        },
        .unused => 0xFF,
        .wave_ram => self.wave_ram[self.waveIndex(addr) orelse return 0xFF],
    };
}

pub fn write(self: *Apu, addr: u16, value: u8) void {
    switch (Area.of(addr)) {
        .registers => {},
        .control => return self.switchPower(value & 0x80 != 0),
        .unused => return,
        .wave_ram => {
            self.wave_ram[self.waveIndex(addr) orelse return] = value;
            return;
        },
    }

    // Switched off, NR10-NR51 can't be written, apart from a DMG's length timers
    switch (addr) {
        IO.NR11 => self.ch1.length = 64 - @as(u16, value & 0x3F),
        IO.NR21 => self.ch2.length = 64 - @as(u16, value & 0x3F),
        IO.NR31 => self.ch3.length = 256 - @as(u16, value),
        IO.NR41 => self.ch4.length = 64 - @as(u16, value & 0x3F),
        else => {},
    }
    if (!self.powered) return;

    const old = self.reg(addr);
    self.regs[addr - IO.NR10] = value;
    switch (addr) {
        // the sweep can't go down and then up without a trigger in between, it switches off
        IO.NR10 => if (self.sweep.subtracted and old & 0x08 != 0 and value & 0x08 == 0) {
            self.ch1.on = false;
        },
        // the DAC's switched off, and so's the channel
        IO.NR12 => if (!self.dacOn(0)) {
            self.ch1.on = false;
        },
        IO.NR22 => if (!self.dacOn(1)) {
            self.ch2.on = false;
        },
        IO.NR30 => if (!self.dacOn(2)) {
            self.ch3.on = false;
        },
        IO.NR42 => if (!self.dacOn(3)) {
            self.ch4.on = false;
        },
        IO.NR14 => if (self.control(&self.ch1, value, 64)) {
            self.ch1.timer = 2048 - self.period(IO.NR13);
            self.ch1.envelope.trigger(self.reg(IO.NR12), self.frame_step);
            self.triggerSweep();
            if (!self.dacOn(0)) self.ch1.on = false;
        },
        IO.NR24 => if (self.control(&self.ch2, value, 64)) {
            self.ch2.timer = 2048 - self.period(IO.NR23);
            self.ch2.envelope.trigger(self.reg(IO.NR22), self.frame_step);
            if (!self.dacOn(1)) self.ch2.on = false;
        },
        IO.NR34 => self.triggerWave(value),
        IO.NR44 => if (self.control(&self.ch4, value, 64)) {
            self.ch4.timer = noisePeriod(self.reg(IO.NR43));
            self.ch4.envelope.trigger(self.reg(IO.NR42), self.frame_step);
            self.ch4.lfsr = 0;
            if (!self.dacOn(3)) self.ch4.on = false;
        },
        else => {},
    }
}

/// NRx4's length timer switch, and the trigger that switches the channel on, it's the same for
/// every channel. Returns whether it's triggered, for the rest of it.
fn control(self: *const Apu, ch: anytype, value: u8, comptime longest: u16) bool {
    const was_enabled = ch.length_enabled;
    ch.length_enabled = value & 0x40 != 0;
    const trigger = value & 0x80 != 0;
    // When DIV-APU's next step doesn't clock the length timers, switching one on clocks it then.
    const between = self.frame_step % 2 == 1;
    if (between and !was_enabled and ch.length_enabled and ch.length > 0) {
        ch.length -= 1;
        if (ch.length == 0 and !trigger) ch.on = false;
    }
    if (!trigger) return false;
    ch.on = true;
    // one that's run out starts over at its longest, less that clock
    if (ch.length == 0) ch.length = if (between and ch.length_enabled) longest - 1 else longest;
    return true;
}

fn triggerSweep(self: *Apu) void {
    const nr10 = self.reg(IO.NR10);
    self.sweep = .{
        .shadow = self.period(IO.NR13),
        .timer = sweepPace(nr10),
        .enabled = nr10 & 0x77 != 0,
    };
    if (nr10 & 0x07 != 0) _ = self.nextPeriod();
}

fn triggerWave(self: *Apu, value: u8) void {
    const ch = &self.ch3;
    // Retriggered just as it reads wave RAM, on a DMG the first byte gets overwritten with the one
    // being read, or the first 4 with the 4 it's in.
    if (ch.on and value & 0x80 != 0 and ch.timer == 1) {
        const byte = (@as(u8, ch.position) + 1) % 32 / 2;
        if (byte < 4) {
            self.wave_ram[0] = self.wave_ram[byte];
        } else {
            const start = byte & ~@as(u8, 3);
            @memcpy(self.wave_ram[0..4], self.wave_ram[start..][0..4]);
        }
    }
    if (!self.control(ch, value, 256)) return;
    // it starts back at the first sample, but carries on playing the last one it read till then
    ch.timer = 2048 - self.period(IO.NR33) + WaveTriggerDelay;
    ch.position = 0;
    if (!self.dacOn(2)) ch.on = false;
}

/// The byte of wave RAM the CPU gets at, null for none. While CH3's playing it has wave RAM, and
/// the CPU gets the byte it's reading whatever the address, but on a DMG only as CH3 reads it.
fn waveIndex(self: *const Apu, addr: u16) ?usize {
    if (!self.ch3.on) return addr - IO.WAVE_RAM;
    if (self.ch3.read_clock != 1) return null;
    return self.ch3.position / 2;
}

fn switchPower(self: *Apu, on: bool) void {
    if (self.powered and !on) {
        // Switching off clears NR10-NR51 and stops everything, though on a DMG the length timers
        // keep their counts.
        @memset(&self.regs, 0);
        self.ch1 = .{ .length = self.ch1.length };
        self.ch2 = .{ .length = self.ch2.length };
        self.ch3 = .{ .length = self.ch3.length };
        self.ch4 = .{ .length = self.ch4.length };
        self.sweep = .{};
    }
    // and switching on starts DIV-APU's steps over
    if (!self.powered and on) self.frame_step = 0;
    self.powered = on;
}

const testing = std.testing;

/// DIV-APU's next `steps`
fn testSteps(apu: *Apu, steps: usize) void {
    for (0..steps) |_| {
        apu.clockDiv(0x1000);
        apu.clockDiv(0);
    }
}

test "NR52 says which channels are on: triggered with their DAC on, until it's switched off" {
    var apu: Apu = .{};
    apu.write(IO.NR52, 0x80);
    apu.write(IO.NR12, 0xF3); // CH1's DAC on
    apu.write(IO.NR14, 0x87);
    apu.write(IO.NR24, 0x80); // CH2's DAC is off, so it doesn't start
    try testing.expectEqual(0x81, apu.read(IO.NR52));

    apu.write(IO.NR12, 0x00); // DAC off
    try testing.expectEqual(0x80, apu.read(IO.NR52));
    apu.write(IO.NR12, 0xF3);
    apu.write(IO.NR14, 0x80);
    apu.write(IO.NR52, 0x00); // switching off stops everything
    try testing.expectEqual(0x00, apu.read(IO.NR52));
}

test "a length timer switches its channel off after 64 - NRx1 of DIV-APU's 256 Hz steps" {
    var apu: Apu = .{};
    apu.write(IO.NR52, 0x80);
    apu.write(IO.NR22, 0x08); // DAC on, silent
    apu.write(IO.NR21, 64 - 3);
    apu.write(IO.NR24, 0xC0); // trigger with the length timer on

    testSteps(&apu, 4); // 2 of them clock it
    try testing.expect(apu.ch2.on);
    testSteps(&apu, 1);
    try testing.expect(!apu.ch2.on);
}

test "switched on between length steps, a length timer's clocked straight away" {
    var apu: Apu = .{};
    apu.write(IO.NR52, 0x80);
    apu.write(IO.NR22, 0x08);
    apu.write(IO.NR21, 64 - 1);
    apu.write(IO.NR24, 0x80); // trigger
    testSteps(&apu, 1); // the next step's odd, it doesn't clock the length timers
    apu.write(IO.NR24, 0x40);
    try testing.expect(!apu.ch2.on);
}

test "CH1's sweep switches it off when the period would go past 0x7FF" {
    var apu: Apu = .{};
    apu.write(IO.NR52, 0x80);
    apu.write(IO.NR12, 0x08);
    apu.write(IO.NR10, 0x11); // a sweep step every 128 Hz, up by period / 2
    apu.write(IO.NR13, 0x00);
    apu.write(IO.NR14, 0x85); // trigger at 0x500, the next's 0x780
    try testing.expect(apu.ch1.on);

    testSteps(&apu, 3); // to 0x780, and the one after that would overflow
    try testing.expect(!apu.ch1.on);
    try testing.expectEqual(0x80, apu.reg(IO.NR13));
}

test "switched off, NR10-NR51 clear and can't be written, apart from a DMG's length timers" {
    var apu: Apu = .{};
    apu.write(IO.NR52, 0x80);
    apu.write(IO.NR50, 0x77);
    apu.write(IO.NR52, 0x00);
    try testing.expectEqual(0x00, apu.read(IO.NR50));
    apu.write(IO.NR50, 0x77);
    try testing.expectEqual(0x00, apu.read(IO.NR50));

    apu.write(IO.NR41, 64 - 2);
    try testing.expectEqual(2, apu.ch4.length);
    try testing.expectEqual(0x00, apu.read(IO.NR41));
}

test "while CH3's playing, the CPU only gets at wave RAM as CH3 reads it" {
    var apu: Apu = .{};
    apu.write(IO.NR52, 0x80);
    apu.write(IO.WAVE_RAM, 0x12);
    apu.write(IO.NR30, 0x80);
    apu.write(IO.NR33, 0xFF); // the highest frequency, a sample every clock
    apu.write(IO.NR34, 0x87);

    apu.tick(0); // still on the delay after the trigger
    try testing.expectEqual(0xFF, apu.read(IO.WAVE_RAM));
    while (apu.ch3.read_clock != 1) apu.tick(0);
    try testing.expectEqual(0x12, apu.read(IO.WAVE_RAM_END)); // the byte it's reading, whatever the address
}

test "frames come out at the sample rate, and the capacitor takes out a constant level" {
    var apu: Apu = .{};
    apu.setSampleRate(1024);
    apu.write(IO.NR52, 0x80);
    apu.write(IO.NR51, 0xFF);
    apu.write(IO.NR50, 0x77);
    apu.write(IO.NR12, 0x08); // DAC on, but CH1's off so it's 0, all the way up at 1

    for (0..100 * 1024) |_| apu.tick(0); // 100 samples' worth
    try testing.expectEqual(100, apu.sample_count);
    try testing.expect(apu.samples[0].left > 0.2);
    try testing.expect(apu.samples[99].left < 0.001);
}
