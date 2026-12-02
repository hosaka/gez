const std = @import("std");

const Region = @import("./memory.zig").Region;
const CartHeader = @import("./cart.zig").CartHeader;

/// A bank's as big as the window it's seen through, 16 KiB of ROM and 8 KiB of RAM
pub const RomBankSize = Region.rom1.size();
pub const RamBankSize = Region.cart_ram.size();

/// The mapper chip on the cart, it sits between the console and the cart's ROM and RAM.
/// The Cart owns the ROM and RAM, the mapper just gets to look at them.
pub const Mbc = union(enum) {
    None: MbcNone,
    Mbc1: Mbc1,
    Mbc2: Mbc2,
    Mbc3: Mbc3,
    Mbc5: Mbc5,

    pub const Kind = std.meta.Tag(Mbc);

    /// What else is on the board for the mapper to look after
    pub const Extras = struct {
        /// MBC3's real-time clock
        timer: bool = false,
        /// MBC5's rumble motor
        rumble: bool = false,
    };

    pub fn init(kind: Kind, rom: []const u8, ram: []u8, extras: Extras) Mbc {
        return switch (kind) {
            .None => Mbc{ .None = MbcNone.init(rom, ram) },
            .Mbc1 => Mbc{ .Mbc1 = Mbc1.init(rom, ram) },
            .Mbc2 => Mbc{ .Mbc2 = Mbc2.init(rom, ram) },
            .Mbc3 => Mbc{ .Mbc3 = Mbc3.init(rom, ram, extras.timer) },
            .Mbc5 => Mbc{ .Mbc5 = Mbc5.init(rom, ram, extras.rumble) },
        };
    }

    pub fn reset(self: *Mbc) void {
        switch (self.*) {
            inline else => |*m| m.reset(),
        }
    }

    /// An M-cycle's gone by
    pub fn tick(self: *Mbc) void {
        switch (self.*) {
            .Mbc3 => |*m| m.tick(),
            else => {},
        }
    }

    /// MBC3's real-time clock, null on a cart without one
    pub fn rtc(self: *Mbc) ?*Rtc {
        return switch (self.*) {
            .Mbc3 => |*m| if (m.rtc) |*clock| clock else null,
            else => null,
        };
    }

    pub fn read(self: *Mbc, addr: u16) u8 {
        return switch (self.*) {
            inline else => |*m| return m.read(addr),
        };
    }

    pub fn write(self: *Mbc, addr: u16, value: u8) void {
        return switch (self.*) {
            inline else => |*m| return m.write(addr, value),
        };
    }
};

/// Where `addr` in a 16 KiB window lands in the ROM. The bank number is wrapped to however
/// many banks the cart actually has.
fn romOffset(rom: []const u8, bank: usize, addr: u16) usize {
    const bank_count = rom.len / RomBankSize;
    return (bank % bank_count) * RomBankSize + addr % RomBankSize;
}

/// The register a write to `addr` goes to, for a mapper whose registers each have a range of the
/// ROM's addresses. Like `Region.of`, they're in address order with no gaps.
fn registerAt(comptime Register: type, addr: u16) Register {
    comptime {
        var next: usize = Region.rom0.range()[0];
        for (std.enums.values(Register)) |register| {
            const first, const last = register.range();
            std.debug.assert(first == next and last >= first);
            next = @as(usize, last) + 1;
        }
        std.debug.assert(next == @as(usize, Region.rom1.range()[1]) + 1);
    }
    inline for (comptime std.enums.values(Register)) |register| {
        const last = comptime register.range()[1];
        if (addr <= last) return register;
    }
    unreachable;
}

/// Where `addr` in the 8 KiB window lands in the RAM. Carts with less RAM than the bank
/// number reaches just see it mirrored.
fn ramOffset(ram: []const u8, bank: usize, addr: u16) usize {
    return (bank * RamBankSize + addr % RamBankSize) % ram.len;
}

/// No mapper, 32 KiB of ROM and maybe 8 KiB of RAM wired straight to the bus. With nothing to
/// switch it on and off the RAM's always there. No licensed game had RAM like this.
/// https://gbdev.io/pandocs/nombc.html
pub const MbcNone = struct {
    rom: []const u8,
    ram: []u8, // empty if the cart has no RAM

    pub fn init(rom: []const u8, ram: []u8) MbcNone {
        return MbcNone{ .rom = rom, .ram = ram };
    }

    pub fn reset(mbc: *MbcNone) void {
        _ = mbc; // no registers
    }

    pub fn read(mbc: *MbcNone, addr: u16) u8 {
        return switch (Region.of(addr)) {
            .rom0, .rom1 => mbc.rom[addr],
            // without RAM nothing drives the bus, it reads as 0xFF
            .cart_ram => if (mbc.ram.len == 0) 0xFF else mbc.ram[ramOffset(mbc.ram, 0, addr)],
            else => unreachable,
        };
    }

    pub fn write(mbc: *MbcNone, addr: u16, value: u8) void {
        switch (Region.of(addr)) {
            // ROM is read-only
            .rom0, .rom1 => {},
            .cart_ram => if (mbc.ram.len != 0) {
                mbc.ram[ramOffset(mbc.ram, 0, addr)] = value;
            },
            else => unreachable,
        }
    }
};

/// https://gbdev.io/pandocs/MBC1.html
pub const Mbc1 = struct {
    rom: []const u8,
    ram: []u8, // empty if the cart has no RAM
    ram_enabled: bool,
    /// lower 5 bits of the ROM bank number
    rom_bank: u5,
    /// RAM bank number, or upper 2 bits of the ROM bank number
    bank_hi: u2,
    /// banking mode select
    mode: u1,
    /// an MBC1M multi-game cart, wired to bank bits 4-5 instead of 5-6
    multicart: bool,

    /// The registers, each written through a quarter of the ROM's addresses
    /// https://gbdev.io/pandocs/MBC1.html#registers
    const Register = enum {
        ram_enable,
        rom_bank,
        bank_hi,
        mode,

        /// First and last address
        fn range(self: Register) struct { u16, u16 } {
            return switch (self) {
                .ram_enable => .{ 0x0000, 0x1FFF },
                .rom_bank => .{ 0x2000, 0x3FFF },
                .bank_hi => .{ 0x4000, 0x5FFF },
                .mode => .{ 0x6000, 0x7FFF },
            };
        }

        fn of(addr: u16) Register {
            return registerAt(Register, addr);
        }
    };

    pub fn init(rom: []const u8, ram: []u8) Mbc1 {
        var mbc = Mbc1{
            .rom = rom,
            .ram = ram,
            .multicart = isMulticart(rom),
            .ram_enabled = undefined,
            .rom_bank = undefined,
            .bank_hi = undefined,
            .mode = undefined,
        };
        mbc.reset();
        return mbc;
    }

    pub fn reset(self: *Mbc1) void {
        self.ram_enabled = false;
        self.rom_bank = 1;
        self.bank_hi = 0;
        self.mode = 0;
    }

    fn ramBank(self: *const Mbc1) usize {
        return if (self.mode == 1) self.bank_hi else 0;
    }

    /// MBC1M carts are 1 MiB of 256 KiB games, and have the next game's header in bank 0x10.
    /// https://gbdev.io/pandocs/MBC1.html#mbc1m-1-mib-multi-game-compilation-carts
    fn isMulticart(rom: []const u8) bool {
        if (rom.len != 0x100000) return false;
        const first, const last = CartHeader.Field.logo.range();
        const logo = rom[first .. last + 1];
        return std.mem.eql(u8, logo, rom[0x10 * RomBankSize + first ..][0..logo.len]);
    }

    /// Where the 2-bit register goes in the bank number. An MBC1M only uses 4 bits of the main
    /// one, though all 5 still count for 0 meaning 1.
    fn bankHi(self: *const Mbc1) usize {
        return @as(usize, self.bank_hi) << if (self.multicart) 4 else 5;
    }

    pub fn read(self: *Mbc1, addr: u16) u8 {
        switch (Region.of(addr)) {
            // bank 0 (or bank 0x20/0x40/0x60 in mode 1 on large carts)
            .rom0 => {
                const bank: usize = if (self.mode == 1) self.bankHi() else 0;
                return self.rom[romOffset(self.rom, bank, addr)];
            },
            // switchable bank
            .rom1 => {
                const low: usize = if (self.multicart) self.rom_bank & 0x0F else self.rom_bank;
                return self.rom[romOffset(self.rom, self.bankHi() | low, addr)];
            },
            .cart_ram => {
                if (!self.ram_enabled or self.ram.len == 0) return 0xFF;
                return self.ram[ramOffset(self.ram, self.ramBank(), addr)];
            },
            else => unreachable,
        }
    }

    pub fn write(self: *Mbc1, addr: u16, value: u8) void {
        switch (Region.of(addr)) {
            // writes to "ROM" are how the game talks to the mapper
            .rom0, .rom1 => switch (Register.of(addr)) {
                .ram_enable => self.ram_enabled = (value & 0x0F) == 0x0A,
                .rom_bank => {
                    // bank 0 can't be selected here, 0 is treated as 1
                    const bank: u5 = @truncate(value);
                    self.rom_bank = if (bank == 0) 1 else bank;
                },
                .bank_hi => self.bank_hi = @truncate(value),
                .mode => self.mode = @truncate(value),
            },
            .cart_ram => {
                if (!self.ram_enabled or self.ram.len == 0) return;
                self.ram[ramOffset(self.ram, self.ramBank(), addr)] = value;
            },
            else => unreachable,
        }
    }
};

/// https://gbdev.io/pandocs/MBC2.html, and Gekkio's GB-CTR for the details
pub const Mbc2 = struct {
    rom: []const u8,
    /// the mapper's own 512 half-bytes, only the bottom 4 bits of each are there
    ram: []u8,
    ram_enabled: bool,
    rom_bank: u4,

    /// Its RAM's built in, the header says the cart has none
    pub const RamSize = 512;

    /// The registers share 0000-3FFF, address bit 8 says which one's written
    /// https://gbdev.io/pandocs/MBC2.html#registers
    const Register = enum {
        ram_enable,
        rom_bank,
        none,

        fn of(addr: u16) Register {
            return switch (Region.of(addr)) {
                .rom0 => if (addr & 0x0100 == 0) .ram_enable else .rom_bank,
                .rom1 => .none,
                else => unreachable,
            };
        }
    };

    pub fn init(rom: []const u8, ram: []u8) Mbc2 {
        std.debug.assert(ram.len == RamSize);
        var mbc = Mbc2{
            .rom = rom,
            .ram = ram,
            .ram_enabled = undefined,
            .rom_bank = undefined,
        };
        mbc.reset();
        return mbc;
    }

    pub fn reset(self: *Mbc2) void {
        self.ram_enabled = false;
        self.rom_bank = 1;
    }

    pub fn read(self: *Mbc2, addr: u16) u8 {
        switch (Region.of(addr)) {
            .rom0 => return self.rom[addr],
            .rom1 => return self.rom[romOffset(self.rom, self.rom_bank, addr)],
            // only address bits 0-8 are wired up, so it repeats all through A000-BFFF, and
            // nothing drives the top 4 data bits, they read as 1s
            .cart_ram => {
                if (!self.ram_enabled) return 0xFF;
                return 0xF0 | self.ram[addr % RamSize];
            },
            else => unreachable,
        }
    }

    pub fn write(self: *Mbc2, addr: u16, value: u8) void {
        switch (Region.of(addr)) {
            // writes to "ROM" are how the game talks to the mapper
            .rom0, .rom1 => switch (Register.of(addr)) {
                .ram_enable => self.ram_enabled = (value & 0x0F) == 0x0A,
                .rom_bank => {
                    // bank 0 can't be selected here, 0 is treated as 1
                    const bank: u4 = @truncate(value);
                    self.rom_bank = if (bank == 0) 1 else bank;
                },
                .none => {},
            },
            .cart_ram => {
                if (!self.ram_enabled) return;
                self.ram[addr % RamSize] = value & 0x0F;
            },
            else => unreachable,
        }
    }
};

/// https://gbdev.io/pandocs/MBC3.html
pub const Mbc3 = struct {
    rom: []const u8,
    ram: []u8, // empty if the cart has no RAM
    /// the real-time clock, on carts with a timer
    rtc: ?Rtc,
    /// an MBC30, with twice the ROM and RAM banks, only Pocket Monsters: Crystal used one
    mbc30: bool,
    /// RAM and the clock both
    ram_enabled: bool,
    rom_bank: u8,
    /// what was written to 4000-5FFF, `Selected` says what it puts at A000-BFFF
    ram_select: u8,
    /// 0x00 was the last thing written to the latch register, so 0x01 latches the clock
    latch_armed: bool,

    /// The registers, each written through a quarter of the ROM's addresses
    /// https://gbdev.io/pandocs/MBC3.html#registers
    const Register = enum {
        ram_enable,
        rom_bank,
        ram_select,
        latch,

        /// First and last address
        fn range(self: Register) struct { u16, u16 } {
            return switch (self) {
                .ram_enable => .{ 0x0000, 0x1FFF },
                .rom_bank => .{ 0x2000, 0x3FFF },
                .ram_select => .{ 0x4000, 0x5FFF },
                .latch => .{ 0x6000, 0x7FFF },
            };
        }

        fn of(addr: u16) Register {
            return registerAt(Register, addr);
        }
    };

    /// What's at A000-BFFF, picked by what was written to 4000-5FFF
    const Selected = union(enum) {
        ram_bank: u8,
        clock: Rtc.Register,
        /// nothing, it reads as 0xFF
        none,

        fn of(ram_select: u8) Selected {
            return switch (ram_select) {
                0x00...0x07 => .{ .ram_bank = ram_select },
                0x08...0x0C => .{ .clock = @fromBackingInt(ram_select) },
                else => .none,
            };
        }
    };

    pub fn init(rom: []const u8, ram: []u8, timer: bool) Mbc3 {
        var mbc = Mbc3{
            .rom = rom,
            .ram = ram,
            .rtc = if (timer) .{} else null,
            .mbc30 = rom.len > 128 * RomBankSize or ram.len > 4 * RamBankSize,
            .ram_enabled = undefined,
            .rom_bank = undefined,
            .ram_select = undefined,
            .latch_armed = undefined,
        };
        mbc.reset();
        return mbc;
    }

    /// The registers power on, the clock keeps going on the battery
    pub fn reset(self: *Mbc3) void {
        self.ram_enabled = false;
        self.rom_bank = 1;
        self.ram_select = 0;
        self.latch_armed = false;
    }

    pub fn tick(self: *Mbc3) void {
        if (self.rtc) |*rtc| rtc.tick();
    }

    pub fn read(self: *Mbc3, addr: u16) u8 {
        switch (Region.of(addr)) {
            .rom0 => return self.rom[addr],
            .rom1 => return self.rom[romOffset(self.rom, self.rom_bank, addr)],
            .cart_ram => {
                if (!self.ram_enabled) return 0xFF;
                return switch (Selected.of(self.ram_select)) {
                    .ram_bank => |bank| if (self.ram.len == 0) 0xFF else self.ram[ramOffset(self.ram, bank, addr)],
                    .clock => |register| if (self.rtc) |*rtc| rtc.read(register) else 0xFF,
                    .none => 0xFF,
                };
            },
            else => unreachable,
        }
    }

    pub fn write(self: *Mbc3, addr: u16, value: u8) void {
        switch (Region.of(addr)) {
            // writes to "ROM" are how the game talks to the mapper
            .rom0, .rom1 => switch (Register.of(addr)) {
                .ram_enable => self.ram_enabled = (value & 0x0F) == 0x0A,
                .rom_bank => {
                    // 7 bits, all of them this time so 0x20, 0x40 and 0x60 can be picked too,
                    // but bank 0 still can't, 0 is treated as 1
                    const bank = value & @as(u8, if (self.mbc30) 0xFF else 0x7F);
                    self.rom_bank = if (bank == 0) 1 else bank;
                },
                .ram_select => self.ram_select = value,
                // writing 0x00 then 0x01 copies the clock's counters to where they're read from
                .latch => {
                    if (self.latch_armed and value == 0x01) {
                        if (self.rtc) |*rtc| rtc.latch();
                    }
                    self.latch_armed = value == 0x00;
                },
            },
            .cart_ram => {
                if (!self.ram_enabled) return;
                switch (Selected.of(self.ram_select)) {
                    .ram_bank => |bank| if (self.ram.len > 0) {
                        self.ram[ramOffset(self.ram, bank, addr)] = value;
                    },
                    .clock => |register| if (self.rtc) |*rtc| rtc.write(register, value),
                    .none => {},
                }
            },
            else => unreachable,
        }
    }
};

/// MBC3's real-time clock: seconds, minutes, hours and a 9-bit day counter. It has its own
/// 32.768 kHz crystal and the cart's battery keeps it going, here it goes by the emulated time
/// so it keeps pace with the game.
/// https://gbdev.io/pandocs/MBC3.html#the-clock-counter-registers
/// What Pan Docs leaves out is from rtc3test, which was checked against the hardware:
/// https://github.com/aaaaaa123456789/rtc3test/blob/master/tests.md
pub const Rtc = struct {
    /// the counters as they go
    live: Counters = .{},
    /// what the game reads, a copy of `live` from the last time it latched them
    latched: Counters = .{},
    /// M-cycles into the current second
    subsecond: u32 = 0,

    /// a second of the crystal's, in the CPU's M-cycles (4 MiHz / 4)
    pub const CyclesPerSecond = 1 << 20;

    /// What 4000-5FFF selects them with
    pub const Register = enum(u8) {
        seconds = 0x08,
        minutes = 0x09,
        hours = 0x0A,
        /// the bottom 8 bits of the day counter
        days_low = 0x0B,
        /// `DaysHigh`
        days_high = 0x0C,
    };

    pub const DaysHigh = packed struct(u8) {
        /// the day counter's top bit
        day8: u1,
        _: u5 = 0,
        /// stops the clock
        halted: bool,
        /// the day counter's gone past 511, it stays set until it's written 0
        carry: bool,
    };

    /// Each counter only has the bits it needs, the rest read as 0
    pub const Counters = struct {
        seconds: u6 = 0,
        minutes: u6 = 0,
        hours: u5 = 0,
        days: u9 = 0,
        halted: bool = false,
        carry: bool = false,

        /// One second on. A counter carries into the next when it goes past 59 (or 23), but one
        /// that's been set past that counts on to the top of its bits and wraps to 0 without carrying.
        fn nextSecond(self: *Counters) void {
            if (count(u6, &self.seconds, 59) and count(u6, &self.minutes, 59) and count(u5, &self.hours, 23)) {
                self.days +%= 1;
                if (self.days == 0) self.carry = true;
            }
        }

        /// Counts on by one, and says whether that carried
        fn count(comptime T: type, counter: *T, last: T) bool {
            if (counter.* == last) {
                counter.* = 0;
                return true;
            }
            counter.* +%= 1;
            return false;
        }

        /// `seconds` on, as if `nextSecond` went that many times. A second at a time while a
        /// counter's been set past where it carries, then all at once.
        fn advance(self: *Counters, seconds: u64) void {
            var left = seconds;
            while (self.seconds > 59 or self.minutes > 59 or self.hours > 23) : (left -= 1) {
                if (left == 0) return;
                self.nextSecond();
            }
            // the day counter goes round every 512 days, the carry says it did
            const round = (std.math.maxInt(u9) + 1) * std.time.s_per_day;
            if (left >= round) self.carry = true;
            left %= round;

            const total = left + self.seconds + @as(u64, self.minutes) * std.time.s_per_min +
                @as(u64, self.hours) * std.time.s_per_hour + @as(u64, self.days) * std.time.s_per_day;
            const days = total / std.time.s_per_day;
            if (days > std.math.maxInt(u9)) self.carry = true;
            self.days = @truncate(days);
            self.hours = @intCast(total % std.time.s_per_day / std.time.s_per_hour);
            self.minutes = @intCast(total % std.time.s_per_hour / std.time.s_per_min);
            self.seconds = @intCast(total % std.time.s_per_min);
        }

        /// What a register reads as
        fn get(self: Counters, register: Register) u8 {
            return switch (register) {
                .seconds => self.seconds,
                .minutes => self.minutes,
                .hours => self.hours,
                .days_low => @truncate(self.days),
                .days_high => @bitCast(DaysHigh{ .day8 = @truncate(self.days >> 8), .halted = self.halted, .carry = self.carry }),
            };
        }

        /// Sets a register, the bits it doesn't have are dropped
        fn set(self: *Counters, register: Register, value: u8) void {
            switch (register) {
                .seconds => self.seconds = @truncate(value),
                .minutes => self.minutes = @truncate(value),
                .hours => self.hours = @truncate(value),
                .days_low => self.days = (self.days & 0x100) | value,
                .days_high => {
                    const high: DaysHigh = @bitCast(value);
                    self.days = (self.days & 0xFF) | @as(u9, high.day8) << 8;
                    self.halted = high.halted;
                    self.carry = high.carry;
                },
            }
        }
    };

    /// How BGB and VBA-M save the clock after the cart's RAM, and other emulators read it: each
    /// register in the bottom byte of a little-endian u32, the counters then what was latched, in
    /// `Register`'s order, then the Unix time it was saved at as an i64.
    /// https://bgb.bircd.org/rtcsave.html
    pub const SaveSize = 2 * register_count * 4 + 8;
    /// Old VBA's, with the time as a u32
    pub const OldSaveSize = SaveSize - 4;

    const register_count = std.enums.values(Register).len;

    pub fn tick(self: *Rtc) void {
        if (self.live.halted) return;
        self.subsecond += 1;
        if (self.subsecond == CyclesPerSecond) {
            self.subsecond = 0;
            self.live.nextSecond();
        }
    }

    /// Copies the counters to where they're read from, so they can be read while they keep going
    pub fn latch(self: *Rtc) void {
        self.latched = self.live;
    }

    pub fn read(self: *const Rtc, register: Register) u8 {
        return self.latched.get(register);
    }

    /// Writes go to the counters themselves, what's read only changes when they're latched again
    pub fn write(self: *Rtc, register: Register, value: u8) void {
        self.live.set(register, value);
        // writing the seconds starts the second over
        if (register == .seconds) self.subsecond = 0;
    }

    /// Writes the clock the way BGB saves it, `now` is the Unix time. How far into the second it
    /// was isn't saved.
    pub fn save(self: *const Rtc, w: *std.Io.Writer, now: i64) std.Io.Writer.Error!void {
        for ([_]Counters{ self.live, self.latched }) |counters| {
            for (std.enums.values(Register)) |register| {
                try w.writeInt(u32, counters.get(register), .little);
            }
        }
        try w.writeInt(i64, now, .little);
    }

    /// Puts the clock back the way `save` (or old VBA) wrote it. The battery kept it going while the
    /// cart was out, so it moves on by the time since then. A time that hasn't come yet (it's saved as
    /// one where there's no clock to go by) leaves it where it was.
    pub fn restore(self: *Rtc, bytes: []const u8, now: i64) void {
        std.debug.assert(bytes.len == SaveSize or bytes.len == OldSaveSize);
        for ([_]*Counters{ &self.live, &self.latched }, 0..) |counters, half| {
            for (std.enums.values(Register), 0..) |register, i| {
                const value = std.mem.readInt(u32, bytes[(half * register_count + i) * 4 ..][0..4], .little);
                counters.set(register, @truncate(value));
            }
        }
        const time = bytes[2 * register_count * 4 ..];
        const saved_at: i64 = if (bytes.len == SaveSize)
            std.mem.readInt(i64, time[0..8], .little)
        else
            std.mem.readInt(u32, time[0..4], .little);
        self.subsecond = 0;
        if (now > saved_at) self.advance(@intCast(@as(i128, now) - saved_at));
    }

    /// Moves the clock on by `seconds`, unless it's halted
    pub fn advance(self: *Rtc, seconds: u64) void {
        if (self.live.halted) return;
        self.live.advance(seconds);
    }
};

/// https://gbdev.io/pandocs/MBC5.html
/// The details are from Gekkio's GB-CTR: https://github.com/Gekkio/gb-ctr
pub const Mbc5 = struct {
    rom: []const u8,
    ram: []u8, // empty if the cart has no RAM
    /// a rumble cart, its motor's on bit 3 of the RAM bank register in place of the RAM's
    rumble: bool,
    ram_enabled: bool,
    /// 9 bits, and bank 0 is bank 0
    rom_bank: u9,
    ram_bank: u4,
    /// the rumble motor's going
    rumbling: bool,

    /// The registers, written through the ROM's addresses
    /// https://gbdev.io/pandocs/MBC5.html#registers
    const Register = enum {
        ram_enable,
        rom_bank_low,
        /// bit 8 of the ROM bank
        rom_bank_high,
        ram_bank,
        none,

        /// First and last address
        fn range(self: Register) struct { u16, u16 } {
            return switch (self) {
                .ram_enable => .{ 0x0000, 0x1FFF },
                .rom_bank_low => .{ 0x2000, 0x2FFF },
                .rom_bank_high => .{ 0x3000, 0x3FFF },
                .ram_bank => .{ 0x4000, 0x5FFF },
                .none => .{ 0x6000, 0x7FFF },
            };
        }

        fn of(addr: u16) Register {
            return registerAt(Register, addr);
        }
    };

    pub fn init(rom: []const u8, ram: []u8, rumble: bool) Mbc5 {
        var mbc = Mbc5{
            .rom = rom,
            .ram = ram,
            .rumble = rumble,
            .ram_enabled = undefined,
            .rom_bank = undefined,
            .ram_bank = undefined,
            .rumbling = undefined,
        };
        mbc.reset();
        return mbc;
    }

    pub fn reset(self: *Mbc5) void {
        self.ram_enabled = false;
        self.rom_bank = 1;
        self.ram_bank = 0;
        self.rumbling = false;
    }

    /// A rumble cart only has bits 0-2 for the RAM bank
    fn ramBank(self: *const Mbc5) usize {
        return if (self.rumble) self.ram_bank & 0x07 else self.ram_bank;
    }

    pub fn read(self: *Mbc5, addr: u16) u8 {
        switch (Region.of(addr)) {
            .rom0 => return self.rom[addr],
            .rom1 => return self.rom[romOffset(self.rom, self.rom_bank, addr)],
            .cart_ram => {
                if (!self.ram_enabled or self.ram.len == 0) return 0xFF;
                return self.ram[ramOffset(self.ram, self.ramBank(), addr)];
            },
            else => unreachable,
        }
    }

    pub fn write(self: *Mbc5, addr: u16, value: u8) void {
        switch (Region.of(addr)) {
            // writes to "ROM" are how the game talks to the mapper
            .rom0, .rom1 => switch (Register.of(addr)) {
                // all 8 bits, unlike MBC1 and MBC3 that only look at the bottom 4
                .ram_enable => self.ram_enabled = value == 0x0A,
                .rom_bank_low => self.rom_bank = (self.rom_bank & 0x100) | value,
                .rom_bank_high => self.rom_bank = (self.rom_bank & 0xFF) | @as(u9, value & 1) << 8,
                .ram_bank => {
                    self.ram_bank = @truncate(value);
                    if (self.rumble) self.rumbling = value & 0x08 != 0;
                },
                .none => {},
            },
            .cart_ram => {
                if (!self.ram_enabled or self.ram.len == 0) return;
                self.ram[ramOffset(self.ram, self.ramBank(), addr)] = value;
            },
            else => unreachable,
        }
    }
};

const testing = std.testing;

/// The first address of one of the cart's windows on the bus
fn start(region: Region) u16 {
    return region.range()[0];
}

/// The last address of one of the cart's windows on the bus
fn end(region: Region) u16 {
    return region.range()[1];
}

/// Writes one of a mapper's registers, at the first of its addresses
fn set(mbc: anytype, register: @TypeOf(mbc.*).Register, value: u8) void {
    mbc.write(register.range()[0], value);
}

test "an MBC1M multicart's 2-bit register picks banks 0x10 apart, and the main one only has 4 bits" {
    // every byte of bank N is N, apart from the logo in banks 0 and 0x10
    const rom = try testing.allocator.alloc(u8, 0x100000);
    defer testing.allocator.free(rom);
    for (0..rom.len / RomBankSize) |bank| @memset(rom[bank * RomBankSize ..][0..RomBankSize], @intCast(bank));
    const logo_start, const logo_end = comptime CartHeader.Field.logo.range();
    const logo: [logo_end - logo_start + 1]u8 = @splat(0xCE);
    rom[logo_start..][0..logo.len].* = logo;

    var mbc1 = Mbc1.init(rom, &.{});
    try testing.expect(!mbc1.multicart);
    set(&mbc1, .bank_hi, 1); // 0x20 on a plain MBC1
    set(&mbc1, .mode, 1);
    try testing.expectEqual(0x20, mbc1.read(start(.rom0)));

    rom[0x10 * RomBankSize + logo_start ..][0..logo.len].* = logo;
    var multicart = Mbc1.init(rom, &.{});
    try testing.expect(multicart.multicart);
    set(&multicart, .bank_hi, 1); // the second game
    set(&multicart, .mode, 1);
    try testing.expectEqual(0x10, multicart.read(start(.rom0)));
    set(&multicart, .rom_bank, 0x12); // bit 4 isn't wired up
    try testing.expectEqual(0x12, multicart.read(start(.rom1)));
    set(&multicart, .rom_bank, 0x10); // but it still stops 0 meaning 1
    try testing.expectEqual(0x10, multicart.read(start(.rom1)));
}

/// A ROM of `banks` 16 KiB banks, where every byte of bank N is N
fn bankedRom(banks: usize) ![]u8 {
    const rom = try testing.allocator.alloc(u8, banks * RomBankSize);
    for (0..banks) |bank| @memset(rom[bank * RomBankSize ..][0..RomBankSize], @truncate(bank));
    return rom;
}

/// Writes one of the clock's registers, the way a game does
fn setClock(mbc: *Mbc3, register: Rtc.Register, value: u8) void {
    set(mbc, .ram_select, @backingInt(register));
    mbc.write(start(.cart_ram), value);
}

/// Reads one of the clock's registers as it was last latched, the way a game does
fn readClock(mbc: *Mbc3, register: Rtc.Register) u8 {
    set(mbc, .ram_select, @backingInt(register));
    return mbc.read(start(.cart_ram));
}

fn latchClock(mbc: *Mbc3) void {
    set(mbc, .latch, 0x00);
    set(mbc, .latch, 0x01);
}

fn runCycles(mbc: *Mbc3, cycles: usize) void {
    for (0..cycles) |_| mbc.tick();
}

test "MBC3 picks any ROM bank but 0 with 7 bits, 0x20, 0x40 and 0x60 too, and an MBC30 with 8" {
    const rom = try bankedRom(128);
    defer testing.allocator.free(rom);
    var mbc = Mbc3.init(rom, &.{}, false);
    try testing.expect(!mbc.mbc30);
    try testing.expectEqual(0, mbc.read(start(.rom0)));
    try testing.expectEqual(1, mbc.read(start(.rom1)));
    for ([_]u8{ 0x20, 0x40, 0x60, 0x7F }) |bank| {
        set(&mbc, .rom_bank, bank);
        try testing.expectEqual(bank, mbc.read(start(.rom1)));
    }
    set(&mbc, .rom_bank, 0x00);
    try testing.expectEqual(1, mbc.read(start(.rom1)));
    set(&mbc, .rom_bank, 0x80); // bit 7 isn't there, so it's 0, which is 1
    try testing.expectEqual(1, mbc.read(start(.rom1)));

    const big = try bankedRom(256);
    defer testing.allocator.free(big);
    var mbc30 = Mbc3.init(big, &.{}, false);
    try testing.expect(mbc30.mbc30);
    set(&mbc30, .rom_bank, 0x80);
    try testing.expectEqual(0x80, mbc30.read(start(.rom1)));
}

test "MBC3's RAM has 4 banks, and it's enabled along with the clock that shares its addresses" {
    const rom = try bankedRom(2);
    defer testing.allocator.free(rom);
    var ram: [4 * RamBankSize]u8 = @splat(0);
    var mbc = Mbc3.init(rom, &ram, true);

    // disabled, reads are 0xFF and writes go nowhere
    mbc.write(start(.cart_ram), 0x42);
    try testing.expectEqual(0xFF, mbc.read(start(.cart_ram)));
    try testing.expectEqual(0, ram[0]);

    set(&mbc, .ram_enable, 0x0A);
    for (0..4) |bank| {
        set(&mbc, .ram_select, @intCast(bank));
        mbc.write(start(.cart_ram) + 0x123, @intCast(0x10 + bank));
    }
    for (0..4) |bank| try testing.expectEqual(0x10 + bank, ram[bank * RamBankSize + 0x123]);

    setClock(&mbc, .minutes, 7);
    latchClock(&mbc);
    try testing.expectEqual(7, readClock(&mbc, .minutes));
    try testing.expectEqual(0x10, ram[0x123]); // the clock isn't in RAM

    set(&mbc, .ram_enable, 0x00);
    try testing.expectEqual(0xFF, readClock(&mbc, .minutes));

    // a cart without a clock has nothing there
    var no_clock = Mbc3.init(rom, &ram, false);
    set(&no_clock, .ram_enable, 0x0A);
    setClock(&no_clock, .minutes, 7);
    latchClock(&no_clock);
    try testing.expectEqual(0xFF, readClock(&no_clock, .minutes));
}

test "MBC3's clock counts seconds, and what's read only changes when it's latched with 0x00 then 0x01" {
    const rom = try bankedRom(2);
    defer testing.allocator.free(rom);
    var mbc = Mbc3.init(rom, &.{}, true);
    set(&mbc, .ram_enable, 0x0A);

    runCycles(&mbc, Rtc.CyclesPerSecond - 1);
    latchClock(&mbc);
    try testing.expectEqual(0, readClock(&mbc, .seconds));
    mbc.tick();
    try testing.expectEqual(0, readClock(&mbc, .seconds));
    set(&mbc, .latch, 0x01); // not without the 0x00 first
    try testing.expectEqual(0, readClock(&mbc, .seconds));
    latchClock(&mbc);
    try testing.expectEqual(1, readClock(&mbc, .seconds));

    // writes go to the counters, not what's read
    setClock(&mbc, .minutes, 5);
    try testing.expectEqual(0, readClock(&mbc, .minutes));
    latchClock(&mbc);
    try testing.expectEqual(5, readClock(&mbc, .minutes));
}

test "MBC3's clock registers only keep the bits they use, the rest read as 0" {
    const rom = try bankedRom(2);
    defer testing.allocator.free(rom);
    var mbc = Mbc3.init(rom, &.{}, true);
    set(&mbc, .ram_enable, 0x0A);

    const registers = [_]Rtc.Register{ .days_high, .seconds, .minutes, .hours, .days_low };
    for (registers) |register| setClock(&mbc, register, 0xFF);
    latchClock(&mbc);
    for (registers, [_]u8{ 0xC1, 0x3F, 0x3F, 0x1F, 0xFF }) |register, expected| {
        try testing.expectEqual(expected, readClock(&mbc, register));
    }
}

test "the clock's counters carry past 59 and 23, ones set past that count to the top of their bits and wrap without carrying" {
    // before and after a second, from rtc3test's
    const cases = [_]struct { Rtc.Counters, Rtc.Counters }{
        .{ .{ .days = 255, .hours = 23, .minutes = 59, .seconds = 59 }, .{ .days = 256 } },
        .{ .{ .hours = 28, .minutes = 63, .seconds = 60 }, .{ .hours = 28, .minutes = 63, .seconds = 61 } },
        .{ .{ .seconds = 63 }, .{} },
        .{ .{ .minutes = 63, .seconds = 59 }, .{} },
        .{ .{ .hours = 31, .minutes = 59, .seconds = 59 }, .{} },
        .{ .{ .minutes = 60, .seconds = 59 }, .{ .minutes = 61 } },
        .{ .{ .hours = 24, .minutes = 59, .seconds = 59 }, .{ .hours = 25 } },
        // past day 511 it's back to 0 with the carry set, which stays set
        .{ .{ .days = 511, .hours = 23, .minutes = 59, .seconds = 59 }, .{ .carry = true } },
        .{ .{ .carry = true }, .{ .seconds = 1, .carry = true } },
    };
    for (cases) |case| {
        var counters, const expected = case;
        counters.nextSecond();
        try testing.expectEqual(expected, counters);
    }
}

test "MBC3's clock stops while it's halted, and writing the seconds starts the second over" {
    const rom = try bankedRom(2);
    defer testing.allocator.free(rom);
    var mbc = Mbc3.init(rom, &.{}, true);
    set(&mbc, .ram_enable, 0x0A);

    runCycles(&mbc, Rtc.CyclesPerSecond / 2);
    setClock(&mbc, .days_high, 0x40);
    runCycles(&mbc, 2 * Rtc.CyclesPerSecond);
    latchClock(&mbc);
    try testing.expectEqual(0, readClock(&mbc, .seconds));
    try testing.expectEqual(0x40, readClock(&mbc, .days_high));

    // it carries on with the half second it had
    setClock(&mbc, .days_high, 0x00);
    runCycles(&mbc, Rtc.CyclesPerSecond / 2);
    latchClock(&mbc);
    try testing.expectEqual(1, readClock(&mbc, .seconds));

    runCycles(&mbc, Rtc.CyclesPerSecond / 2);
    setClock(&mbc, .seconds, 10);
    runCycles(&mbc, Rtc.CyclesPerSecond - 1);
    latchClock(&mbc);
    try testing.expectEqual(10, readClock(&mbc, .seconds));
    mbc.tick();
    latchClock(&mbc);
    try testing.expectEqual(11, readClock(&mbc, .seconds));
}

test "MBC3's registers power on again, its clock keeps going on the battery" {
    const rom = try bankedRom(4);
    defer testing.allocator.free(rom);
    var mbc = Mbc3.init(rom, &.{}, true);
    set(&mbc, .ram_enable, 0x0A);
    set(&mbc, .rom_bank, 3);
    setClock(&mbc, .hours, 12);

    mbc.reset();
    try testing.expectEqual(1, mbc.read(start(.rom1)));
    try testing.expectEqual(0xFF, mbc.read(start(.cart_ram)));
    set(&mbc, .ram_enable, 0x0A);
    latchClock(&mbc);
    try testing.expectEqual(12, readClock(&mbc, .hours));
}

test "moving the clock's counters on all at once is the same as a second at a time" {
    const starts = [_]Rtc.Counters{
        .{},
        .{ .days = 510, .hours = 23, .minutes = 59, .seconds = 30 },
        .{ .days = 3, .hours = 12, .minutes = 34, .seconds = 56, .carry = true },
        // set past where they carry, they count to the top of their bits first
        .{ .hours = 28, .minutes = 63, .seconds = 60 },
        .{ .days = 511, .hours = 31, .minutes = 59, .seconds = 59 },
    };
    const seconds = [_]u64{ 0, 1, 59, 3599, 3600, 86399, 86400 + 3661, 3 * 86400 + 5 };
    for (starts) |from| for (seconds) |n| {
        var stepped = from;
        for (0..n) |_| stepped.nextSecond();
        var advanced = from;
        advanced.advance(n);
        try testing.expectEqual(stepped, advanced);
    };

    // a lot longer than the day counter goes round in
    var counters: Rtc.Counters = .{ .days = 2, .hours = 1 };
    counters.advance(1000 * std.time.s_per_day + 5);
    try testing.expectEqual(Rtc.Counters{ .days = (2 + 1000) % 512, .hours = 1, .seconds = 5, .carry = true }, counters);
}

test "MBC3's clock is saved the way BGB does it, and catches up on the time it was saved for" {
    var rtc: Rtc = .{};
    rtc.write(.days_high, 0x01); // day 256
    rtc.write(.hours, 23);
    rtc.write(.minutes, 59);
    rtc.write(.seconds, 58);
    rtc.latch();
    rtc.write(.minutes, 7);

    var bytes: [Rtc.SaveSize]u8 = undefined;
    var w: std.Io.Writer = .fixed(&bytes);
    try rtc.save(&w, 1_000_000);
    try testing.expectEqualSlices(u8, &.{
        58, 0, 0, 0, 7, 0, 0, 0, 23, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, // counters
        58, 0, 0, 0, 59, 0, 0, 0, 23, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, // latched
        0x40, 0x42, 0x0F, 0, 0, 0, 0, 0, // 1,000,000
    }, &bytes);

    // a day, an hour, a minute and 3 seconds later
    var restored: Rtc = .{};
    restored.restore(&bytes, 1_000_000 + 90063);
    try testing.expectEqual(Rtc.Counters{ .days = 258, .minutes = 9, .seconds = 1 }, restored.live);
    try testing.expectEqual(rtc.latched, restored.latched);

    // old VBA's has a 32-bit time
    var old: Rtc = .{};
    old.restore(bytes[0..Rtc.OldSaveSize], 1_000_000 + 2);
    try testing.expectEqual(Rtc.Counters{ .days = 256, .hours = 23, .minutes = 8, .seconds = 0 }, old.live);
}

test "MBC3's clock stays where it was saved while it's halted, or when the time it was saved at hasn't come yet" {
    var rtc: Rtc = .{};
    rtc.write(.seconds, 10);
    var bytes: [Rtc.SaveSize]u8 = undefined;
    var w: std.Io.Writer = .fixed(&bytes);

    // saved where there's no clock to go by
    try rtc.save(&w, 0x7FFFFFFF_7FFFFFFF);
    var restored: Rtc = .{};
    restored.restore(&bytes, 1_000_000);
    try testing.expectEqual(10, restored.live.seconds);

    rtc.write(.days_high, 0x40);
    w = .fixed(&bytes);
    try rtc.save(&w, 0);
    restored.restore(&bytes, 1_000_000);
    try testing.expectEqual(Rtc.Counters{ .seconds = 10, .halted = true }, restored.live);
}

test "MBC5 picks any of 512 ROM banks with 9 bits, bank 0 too" {
    const rom = try bankedRom(512);
    defer testing.allocator.free(rom);
    var mbc = Mbc5.init(rom, &.{}, false);
    try testing.expectEqual(1, mbc.read(start(.rom1)));
    set(&mbc, .rom_bank_low, 0x00);
    try testing.expectEqual(0, mbc.read(start(.rom1)));
    set(&mbc, .rom_bank_low, 0x20);
    try testing.expectEqual(0x20, mbc.read(start(.rom1)));
    // bit 8's in its own register, banks 0x100-0x1FF read as their bottom byte
    set(&mbc, .rom_bank_high, 0xFF);
    try testing.expectEqual(0x20, mbc.read(start(.rom1)));
    try testing.expectEqual(0x120, mbc.rom_bank);
    mbc.write(Mbc5.Register.rom_bank_low.range()[1], 0x00);
    try testing.expectEqual(0x100, mbc.rom_bank);
    mbc.write(Mbc5.Register.rom_bank_high.range()[1], 0x00);
    try testing.expectEqual(0, mbc.rom_bank);
    set(&mbc, .none, 0xFF);
    try testing.expectEqual(0, mbc.read(start(.rom0)));
    try testing.expectEqual(0, mbc.read(start(.rom1)));
}

test "MBC5's RAM has 16 banks, and only 0x0A switches it on" {
    const rom = try bankedRom(2);
    defer testing.allocator.free(rom);
    var ram: [16 * RamBankSize]u8 = @splat(0);
    var mbc = Mbc5.init(rom, &ram, false);

    set(&mbc, .ram_enable, 0x0A);
    for (0..16) |bank| {
        set(&mbc, .ram_bank, @intCast(bank));
        mbc.write(start(.cart_ram), @intCast(0x40 + bank));
    }
    for (0..16) |bank| try testing.expectEqual(0x40 + bank, ram[bank * RamBankSize]);
    set(&mbc, .ram_bank, 0xF3); // only 4 bits
    try testing.expectEqual(0x43, mbc.read(start(.cart_ram)));

    // the top 4 bits count too, unlike MBC1's
    set(&mbc, .ram_enable, 0x1A);
    try testing.expectEqual(0xFF, mbc.read(start(.cart_ram)));
    set(&mbc, .ram_enable, 0x0A);
    try testing.expectEqual(0x43, mbc.read(start(.cart_ram)));
}

test "MBC5's rumble motor is on bit 3 of the RAM bank, so a rumble cart only has 8" {
    const rom = try bankedRom(2);
    defer testing.allocator.free(rom);
    var ram: [16 * RamBankSize]u8 = @splat(0);
    var mbc = Mbc5.init(rom, &ram, true);
    set(&mbc, .ram_enable, 0x0A);

    set(&mbc, .ram_bank, 0x0B);
    try testing.expect(mbc.rumbling);
    mbc.write(start(.cart_ram), 0x42);
    try testing.expectEqual(0x42, ram[3 * RamBankSize]);
    set(&mbc, .ram_bank, 0x03);
    try testing.expect(!mbc.rumbling);
    try testing.expectEqual(0x42, mbc.read(start(.cart_ram)));
}

test "without a mapper a cart's RAM is always on, and there's nothing to switch banks" {
    const rom = try bankedRom(2);
    defer testing.allocator.free(rom);
    var ram: [RamBankSize]u8 = @splat(0);
    var mbc = MbcNone.init(rom, &ram);
    mbc.write(start(.cart_ram), 0x42);
    mbc.write(end(.cart_ram), 0x24);
    try testing.expectEqual(0x42, ram[0]);
    try testing.expectEqual(0x24, mbc.read(end(.cart_ram)));
    // where a mapper's registers would be
    mbc.write(0x0000, 0x00);
    mbc.write(0x2000, 0x00);
    mbc.write(0x4000, 0x01);
    try testing.expectEqual(0x42, mbc.read(start(.cart_ram)));
    try testing.expectEqual(1, mbc.read(start(.rom1)));

    var no_ram = MbcNone.init(rom, &.{});
    no_ram.write(start(.cart_ram), 0x42);
    try testing.expectEqual(0xFF, no_ram.read(start(.cart_ram)));
}

test "MBC2's registers share 0000-3FFF, address bit 8 says which, and it has 16 ROM banks" {
    const rom = try bankedRom(16);
    defer testing.allocator.free(rom);
    var ram: [Mbc2.RamSize]u8 = @splat(0);
    var mbc = Mbc2.init(rom, &ram);
    try testing.expectEqual(1, mbc.read(start(.rom1)));
    mbc.write(0x2100, 0x05);
    try testing.expectEqual(5, mbc.read(start(.rom1)));
    mbc.write(0x0100, 0x07); // bit 8 set, wherever it is
    try testing.expectEqual(7, mbc.read(start(.rom1)));
    mbc.write(0x3EFF, 0x03); // bit 8 clear, that's the RAM switch
    try testing.expectEqual(7, mbc.read(start(.rom1)));
    mbc.write(0x2100, 0x1C); // only 4 bits
    try testing.expectEqual(0x0C, mbc.read(start(.rom1)));
    mbc.write(0x2100, 0x10); // which makes this 0, and so 1
    try testing.expectEqual(1, mbc.read(start(.rom1)));
    mbc.write(0x4100, 0x02); // nothing past 3FFF
    try testing.expectEqual(1, mbc.read(start(.rom1)));
    try testing.expectEqual(0, mbc.read(start(.rom0)));
}

test "MBC2's RAM is 512 half-bytes repeating all through A000-BFFF, the top 4 bits read as 1s" {
    const rom = try bankedRom(2);
    defer testing.allocator.free(rom);
    var ram: [Mbc2.RamSize]u8 = @splat(0);
    var mbc = Mbc2.init(rom, &ram);
    try testing.expectEqual(0xFF, mbc.read(start(.cart_ram)));

    mbc.write(0x0000, 0x1A); // only the bottom 4 bits count
    mbc.write(start(.cart_ram), 0x35);
    mbc.write(start(.cart_ram) + Mbc2.RamSize - 1, 0xAC);
    try testing.expectEqual(0x05, ram[0]);
    try testing.expectEqual(0x0C, ram[511]);
    try testing.expectEqual(0xF5, mbc.read(start(.cart_ram)));
    try testing.expectEqual(0xF5, mbc.read(start(.cart_ram) + 11 * Mbc2.RamSize));
    try testing.expectEqual(0xFC, mbc.read(end(.cart_ram)));

    mbc.write(0x0100, 0x0B); // bit 8 set, that's the ROM bank
    try testing.expectEqual(0xF5, mbc.read(start(.cart_ram)));
    mbc.write(0x0000, 0x0B);
    try testing.expectEqual(0xFF, mbc.read(start(.cart_ram)));
    mbc.write(start(.cart_ram), 0x01);
    mbc.write(0x0000, 0x0A);
    try testing.expectEqual(0xF5, mbc.read(start(.cart_ram)));
}
