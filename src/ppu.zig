const std = @import("std");

const Mmu = @import("./memory.zig").Mmu;
const IO = @import("./memory.zig").IO;
const IRQ = @import("./memory.zig").IRQ;

const PixelsPerByte = 4;
const PixelFifoSize = 0xF;

const TicksPerOAM = 80;
const TicksPerScanline = 456;

const TicksPerDrawMin = 172;
const TicksPerDrawMax = 289;
const TicksPerHblankMin = 87;
const TicksPerHblankMax = 204;
const TicksPerVblank = 4560;

const ScreenScanlines = ScreenHeight + 10;

/// LCD Control Register
const LCDC = struct {
    const PPU_ENABLE: u8 = 1 << 7;
    const WINDOW_TILEMAP: u8 = 1 << 6;
    const WINDOW_ENABLE: u8 = 1 << 5;
    const BG_WINDOW_TILES: u8 = 1 << 4;
    const BG_TILE_MAP: u8 = 1 << 3;
    const OBJ_SIZE: u8 = 1 << 2;
    const OBJ_ENABLE: u8 = 1 << 1;
    const BG_WINDOW_ENABLE: u8 = 1 << 0;
};

/// LCD Status Register
const STAT = struct {
    const LYC_IRQ: u8 = 1 << 6; // LYC == LY
    const OAM_IRQ: u8 = 1 << 5; // mode 2
    const VBLANK_IRQ: u8 = 1 << 4; // mode 1
    const HBLANK_IRQ: u8 = 1 << 3; // mode 0
    const LYC_LY_EQUAL: u8 = 1 << 2; // aka coincidence flag
    const PPU_MODE: u8 = 1 << 1 | 1 << 0;
};

/// PPU Modes
const MODE = struct {
    const OAM: u8 = 0x02; // 80 dots
    const DRAW: u8 = 0x03; // 172 ~ 289 dots
    const HBLANK: u8 = 0x00; // 376
    const VBLANK: u8 = 0x01; // 4560 dots (10 scanlines)
};

/// VRAM Offsets
const VRAM = struct {
    const TILE_BLOCK_0: u16 = 0x8000; // aka unsigned addressing
    const TILE_BLOCK_1: u16 = 0x8800; // aka signed addressing
    const TILE_BLOCK_2: u16 = 0x9000;
    const TILE_MAP_0: u16 = 0x9800;
    const TILE_MAP_1: u16 = 0x9C00;
};

const Sprite = packed struct {
    y: u8,
    x: u8,
    tile_id: u8,
};

const Pixel = packed struct {
    color: u2,
    palette: u3,
    bg_priority: u1,
};

/// One of the 4 DMG shades, after the palette has been applied.
/// The PPU only deals in shades, it's up to the frontend to pick actual colours.
pub const Shade = enum(u2) { white, light, dark, black };

pub const Ppu = @This();

pub const ScreenWidth: u8 = 160;
pub const ScreenHeight: u8 = 144;
pub const TicksPerFrame = 70224;

mmu: *Mmu,
line: u8, // the line the PPU is on
dot: u16, // dots into the line, 0-455
lcd_just_on: bool, // on the first line since the LCD was switched on
mode3_length: u16, // drawing takes longer with fine scrolling
stat_irq: bool, // the STAT interrupt line, it fires on the way up
bg_fifo: [PixelFifoSize]Pixel,
sprite_fifo: [PixelFifoSize]Pixel,
framebuffer: [ScreenHeight][ScreenWidth]Shade,

pub fn init(mmu: *Mmu) !Ppu {
    const pixel = comptime Pixel{
        .color = 0,
        .palette = 0,
        .bg_priority = 0,
    };
    return Ppu{
        .mmu = mmu,
        .line = 0,
        .dot = 0,
        .lcd_just_on = false,
        .mode3_length = 172,
        .stat_irq = false,
        .bg_fifo = @splat(pixel),
        .sprite_fifo = @splat(pixel),
        .framebuffer = @splat(@splat(.white)),
    };
}

/// Where the PPU is when the bootrom hands over, for skipping it: 24 dots before the end of
/// line 153, where LY already reads 0. LY goes to 1 120 M-cycles after 0x0100.
pub fn setup(self: *Ppu) void {
    self.line = 153;
    self.dot = TicksPerScanline - 24;
}

pub fn tick(self: *Ppu, cpu_ticks: usize) void {
    const lcdc = self.mmu.mem[IO.LCDC];
    if ((lcdc & LCDC.PPU_ENABLE) == 0) {
        // switched off, the PPU waits at the start of line 0 and STAT reads as mode 0
        // the LY=LYC flag keeps whatever it was, as nothing's comparing
        // https://gbdev.io/pandocs/STAT.html
        self.line = 0;
        self.dot = 0;
        self.mmu.mem[IO.LY] = 0;
        self.mmu.mem[IO.STAT] &= ~STAT.PPU_MODE;
        self.mmu.ppu_locks = .{};
        self.lcd_just_on = true;
        return;
    }

    const before = self.dot;
    self.dot += @intCast(cpu_ticks);
    if (before < TicksPerOAM and self.dot >= TicksPerOAM) {
        // the low 3 bits of SCX make drawing take longer, with the pixels it throws away
        self.mode3_length = 172 + (self.mmu.mem[IO.SCX] & 0x07);
    }
    if (self.dot >= TicksPerScanline) {
        self.dot -= TicksPerScanline;
        self.line = if (self.line == 153) 0 else self.line + 1;
        self.lcd_just_on = false;
    }

    const status = self.mmu.mem[IO.STAT];
    const old_mode = status & STAT.PPU_MODE;
    const mode = self.currentMode();
    if (mode != old_mode) {
        if (mode == MODE.HBLANK and old_mode == MODE.DRAW) self.drawScanline(self.line);
        if (mode == MODE.VBLANK) self.mmu.mem[IO.IF] |= IRQ.VBLANK;
    }

    const ly = self.currentLy();
    self.mmu.mem[IO.LY] = ly;

    // LY changes 4 dots before the line does, and LY=LYC is false for those 4 dots,
    // apart from line 153 where LY has been 0 for a while already
    const ly_changing = self.dot >= TicksPerScanline - 4 and self.line != 153;
    const lyc_equal = !ly_changing and ly == self.mmu.mem[IO.LYC];

    // The STAT interrupt goes off when any of the conditions it's watching becomes true, while
    // none of them were, so one that stays true blocks the others. The OAM one also goes off
    // as VBlank starts.
    // https://gbdev.io/pandocs/Interrupt_Sources.html#int-48--stat-interrupt
    const oam_start = mode == MODE.OAM or (self.line == 144 and self.dot == 0);
    const stat_irq = (lyc_equal and status & STAT.LYC_IRQ != 0) or
        (oam_start and status & STAT.OAM_IRQ != 0) or
        (mode == MODE.VBLANK and status & STAT.VBLANK_IRQ != 0) or
        (mode == MODE.HBLANK and status & STAT.HBLANK_IRQ != 0);
    if (stat_irq and !self.stat_irq) self.mmu.mem[IO.IF] |= IRQ.LCD;
    self.stat_irq = stat_irq;

    self.mmu.mem[IO.STAT] = (status & ~(STAT.PPU_MODE | STAT.LYC_LY_EQUAL)) |
        (if (lyc_equal) STAT.LYC_LY_EQUAL else 0) | mode;

    // What the CPU's locked out of doesn't quite line up with STAT. Reads of OAM are locked from
    // when LY changes for the next line's OAM scan, and reads of VRAM 4 dots before drawing.
    // Writes to OAM are locked for the OAM scan apart from its last 4 dots, and both are
    // locked while drawing. The first line after switching on has no OAM scan.
    const visible = self.line < ScreenHeight;
    const drawn = self.dot >= TicksPerOAM + self.mode3_length;
    const drawing = visible and self.dot >= TicksPerOAM and !drawn;
    const oam_scan = visible and self.dot < TicksPerOAM and !self.lcd_just_on;
    const next_line_visible = self.line < ScreenHeight - 1 or self.line == 153;
    const vram_read_from: u16 = if (self.lcd_just_on) TicksPerOAM else TicksPerOAM - 4;
    self.mmu.ppu_locks = .{
        .oam_read = oam_scan or drawing or (ly_changing and next_line_visible),
        .oam_write = (oam_scan and self.dot < TicksPerOAM - 4) or drawing,
        .vram_read = visible and self.dot >= vram_read_from and !drawn,
        .vram_write = drawing,
    };
}

fn currentMode(self: *const Ppu) u8 {
    if (self.line >= ScreenHeight) return MODE.VBLANK;
    if (self.dot < TicksPerOAM) return if (self.lcd_just_on) MODE.HBLANK else MODE.OAM;
    if (self.dot < TicksPerOAM + self.mode3_length) return MODE.DRAW;
    return MODE.HBLANK;
}

/// LY goes up 4 dots before the line ends, and on line 153 it only reads 153 for the first
/// M-cycle before it's 0
fn currentLy(self: *const Ppu) u8 {
    if (self.line == 153 and self.dot >= 4) return 0;
    if (self.dot >= TicksPerScanline - 4) return self.line + 1;
    return self.line;
}

fn drawScanline(self: *Ppu, ly: u16) void {
    const lcdc = self.mmu.read(IO.LCDC);

    // background tiles
    if (lcdc & LCDC.BG_WINDOW_ENABLE != 0) {
        const scroll_x = self.mmu.read(IO.SCX);
        const scroll_y = self.mmu.read(IO.SCY);

        const use_signed_index = (lcdc & LCDC.BG_WINDOW_TILES) == 0;
        const tile_data_base: u16 = if (use_signed_index) VRAM.TILE_BLOCK_1 else VRAM.TILE_BLOCK_0;
        const tile_map_base: u16 = if (lcdc & LCDC.BG_TILE_MAP != 0) VRAM.TILE_MAP_1 else VRAM.TILE_MAP_0;

        const y = scroll_y +% @as(u8, @intCast(ly)); // vertical position on screen (with wrapping)
        const tile_y: u16 = (y / 8) % 32; // Wrap at 32 tiles

        for (0..ScreenWidth) |screen_x| {
            const x = @as(u8, @intCast(screen_x)) +% scroll_x; // horizontal position on screen (with wrapping)
            const tile_x = (x / 8) % 32; // Wrap at 32 tiles
            const tile_map_index = tile_map_base + tile_y * 32 + tile_x;

            // straight from VRAM, the CPU's locked out of it while the PPU draws but the PPU isn't
            var tile_id: u8 = self.mmu.mem[tile_map_index];
            if (use_signed_index) {
                const signed_id: i8 = @bitCast(tile_id);
                tile_id = @as(u8, @intCast(@as(i16, signed_id) + 128));
            }

            const tile_address: u16 = tile_data_base + @as(u16, tile_id) * 16 + (y % 8) * 2;
            const low_byte = self.mmu.mem[tile_address];
            const high_byte = self.mmu.mem[tile_address + 1];

            const pixel_index: u3 = @intCast(7 - (x % 8)); // MSB first
            const lo_bit: u8 = (low_byte >> pixel_index) & 1;
            const hi_bit: u8 = (high_byte >> pixel_index) & 1;
            const color_id: u2 = @truncate((hi_bit << 1) | lo_bit);

            // the tile gives a colour *index*, BGP maps each index to an actual shade
            // https://gbdev.io/pandocs/Palettes.html
            const bgp = self.mmu.read(IO.BGP);
            const shade: Shade = @fromBackingInt(@as(u2, @truncate(bgp >> (@as(u3, color_id) * 2))));

            self.framebuffer[ly][screen_x] = shade;
        }
    }

    // window tiles
    // if (lcdc & LCDC.WINDOW_ENABLE != 0) {
    //     const window_x = self.mmu.read(IO.WX);
    //     const window_y = self.mmu.read(IO.WY);
    // }

    // sprites
    // if (lcdc & LCDC.OBJ_ENABLE != 0) {
    //     const double = lcdc & LCDC.OBJ_SIZE != 0;
    //     const sprites: [40]Sprite = @ptrCast(&self.mmu.oam);
    // }
}

pub fn isEnabled(self: *Ppu) bool {
    return self.mmu.read(IO.LCDC) & LCDC.PPU_ENABLE != 0;
}

const testing = std.testing;

fn modeOf(mmu: *Mmu) u8 {
    return mmu.read(IO.STAT) & STAT.PPU_MODE;
}

test "with the LCD off it's line 0 in mode 0, and the first line back on has no OAM scan" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    var ppu = try Ppu.init(&mmu);

    mmu.write(IO.LCDC, LCDC.PPU_ENABLE);
    while (modeOf(&mmu) != MODE.VBLANK) ppu.tick(4);

    // games switch the LCD off during VBlank
    mmu.write(IO.LCDC, 0);
    ppu.tick(4);
    try testing.expectEqual(0, mmu.read(IO.LY));
    try testing.expectEqual(MODE.HBLANK, modeOf(&mmu));

    mmu.write(IO.LCDC, LCDC.PPU_ENABLE);
    var dots: usize = 0;
    while (modeOf(&mmu) == MODE.HBLANK) : (dots += 4) ppu.tick(4);
    try testing.expectEqual(80, dots);
    try testing.expectEqual(MODE.DRAW, modeOf(&mmu));

    // and it's still a whole line long, though LY gets to 1 4 dots early
    while (mmu.read(IO.LY) == 0) : (dots += 4) ppu.tick(4);
    try testing.expectEqual(452, dots);
    try testing.expectEqual(MODE.HBLANK, modeOf(&mmu));
    ppu.tick(4);
    try testing.expectEqual(MODE.OAM, modeOf(&mmu));
}

test "LY reads 153 only at the start of line 153, then 0 for the rest of it" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    var ppu = try Ppu.init(&mmu);

    mmu.write(IO.LCDC, LCDC.PPU_ENABLE);
    mmu.write(IO.LYC, 0);
    while (ppu.line != 153) ppu.tick(4);
    try testing.expectEqual(153, mmu.read(IO.LY));

    ppu.tick(4);
    try testing.expectEqual(0, mmu.read(IO.LY));
    ppu.tick(4);
    try testing.expectEqual(153, ppu.line); // it's still VBlank on line 153
    try testing.expectEqual(MODE.VBLANK, modeOf(&mmu));
    try testing.expect(mmu.read(IO.STAT) & STAT.LYC_LY_EQUAL != 0); // and LYC=0 matches already

    while (ppu.line == 153) ppu.tick(4);
    try testing.expectEqual(0, mmu.read(IO.LY));
    try testing.expectEqual(MODE.OAM, modeOf(&mmu));
}
