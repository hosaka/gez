const std = @import("std");

const Mmu = @import("./memory.zig").Mmu;
const IO = @import("./memory.zig").IO;
const IRQ = @import("./memory.zig").IRQ;
const Region = @import("./memory.zig").Region;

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

/// An object in OAM
/// https://gbdev.io/pandocs/OAM.html
const Sprite = packed struct {
    y: u8, // screen position + 16
    x: u8, // screen position + 8
    tile_id: u8,
    flags: Flags,

    const Flags = packed struct(u8) {
        cgb_palette: u3,
        cgb_bank: u1,
        palette: u1, // OBP0 or OBP1
        x_flip: bool,
        y_flip: bool,
        behind_bg: bool, // BG colours 1-3 are drawn over it
    };
};

/// The most objects the PPU draws on a line
const SpritesPerLine = 10;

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
mode3_length: u16, // drawing takes longer with fine scrolling and objects
sprites: [SpritesPerLine]Sprite, // OAM scan found these on this line, in drawing order
sprite_count: u8,
wy_matched: bool, // WY has equalled LY at the start of a line this frame
window_line: u8, // the window's own line counter, it only goes up on lines the window's drawn on
window_x: ?u8, // WX, if the window's drawn on this line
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
        .sprites = undefined,
        .sprite_count = 0,
        .wy_matched = false,
        .window_line = 0,
        .window_x = null,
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
        self.wy_matched = false;
        self.window_line = 0;
        return;
    }

    if (self.dot == 0) self.startLine();
    const before = self.dot;
    self.dot += @intCast(cpu_ticks);
    if (before < TicksPerOAM and self.dot >= TicksPerOAM and self.line < ScreenHeight) {
        self.scanOam();
        self.window_x = self.windowOnLine();
        self.mode3_length = self.drawingLength();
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

    self.mmu.mem[IO.LY] = self.currentLy();
    const lyc_equal = if (self.comparedLy()) |ly| ly == self.mmu.mem[IO.LYC] else false;

    // The STAT interrupt goes off when any of the conditions it's watching becomes true, while
    // none of them were, so one that stays true blocks the others. The OAM one also goes off
    // as VBlank starts.
    // https://gbdev.io/pandocs/Interrupt_Sources.html#int-48--stat-interrupt
    const oam_start = mode == MODE.OAM or (self.line == 144 and self.dot == 0);
    const stat_irq = (lyc_equal and status & STAT.LYC_IRQ != 0) or
        (oam_start and status & STAT.OAM_IRQ != 0) or
        (mode == MODE.VBLANK and status & STAT.VBLANK_IRQ != 0) or
        (self.hblankInterrupt(mode) and status & STAT.HBLANK_IRQ != 0);
    if (stat_irq and !self.stat_irq) self.mmu.mem[IO.IF] |= IRQ.LCD;
    self.stat_irq = stat_irq;

    // the last M-cycle of VBlank reads as mode 0, like the end of any line before a visible one
    const line_ending = self.dot >= TicksPerScanline - 4;
    const stat_mode = if (self.line == 153 and line_ending) MODE.HBLANK else mode;
    self.mmu.mem[IO.STAT] = (status & ~(STAT.PPU_MODE | STAT.LYC_LY_EQUAL)) |
        (if (lyc_equal) STAT.LYC_LY_EQUAL else 0) | stat_mode;

    // What the CPU's locked out of doesn't quite line up with STAT. Reads of OAM are locked from
    // when LY changes for the next line's OAM scan, and reads of VRAM 4 dots before drawing.
    // Writes to OAM are locked for the OAM scan apart from its last 4 dots, and both are
    // locked while drawing. The first line after switching on has no OAM scan.
    const visible = self.line < ScreenHeight;
    const drawn = self.dot >= self.drawingEnd() - ModeFlagEarly;
    const drawing = visible and self.dot >= TicksPerOAM and !drawn;
    const oam_scan = visible and self.dot < TicksPerOAM and !self.lcd_just_on;
    const next_line_visible = self.line < ScreenHeight - 1 or self.line == 153;
    const vram_read_from: u16 = if (self.lcd_just_on) TicksPerOAM else TicksPerOAM - 4;
    self.mmu.ppu_locks = .{
        .oam_read = oam_scan or drawing or (line_ending and next_line_visible),
        .oam_write = (oam_scan and self.dot < TicksPerOAM - 4) or drawing,
        .vram_read = visible and self.dot >= vram_read_from and !drawn,
        .vram_write = drawing,
    };
}

/// STAT reads mode 0 3 dots before drawing's actually done, which is when the HBlank interrupt
/// goes off
const ModeFlagEarly = 3;

fn drawingEnd(self: *const Ppu) u16 {
    return TicksPerOAM + self.mode3_length;
}

/// HBlank as far as the STAT interrupt's concerned, which only starts once drawing's done
fn hblankInterrupt(self: *const Ppu, mode: u8) bool {
    return mode == MODE.HBLANK and (self.dot < TicksPerOAM or self.dot >= self.drawingEnd());
}

fn currentMode(self: *const Ppu) u8 {
    if (self.line >= ScreenHeight) return MODE.VBLANK;
    if (self.dot < TicksPerOAM) return if (self.lcd_just_on) MODE.HBLANK else MODE.OAM;
    if (self.dot < self.drawingEnd() - ModeFlagEarly) return MODE.DRAW;
    return MODE.HBLANK;
}

/// LY goes up 4 dots before the line ends. 153 only shows for those 4 dots, LY reads 0 from the
/// start of line 153.
fn currentLy(self: *const Ppu) u8 {
    if (self.line == 153) return 0;
    if (self.dot >= TicksPerScanline - 4) return self.line + 1;
    return self.line;
}

/// What LYC is compared with: nothing while LY changes, and on line 153 it's still 153 for the
/// first 4 dots although LY reads 0 by then
fn comparedLy(self: *const Ppu) ?u8 {
    if (self.line == 153) return if (self.dot < 4) 153 else 0;
    if (self.dot >= TicksPerScanline - 4) return null;
    return self.line;
}

/// WY is compared with LY as each line starts. Once they've matched, the window can show for the
/// rest of the frame.
/// https://gbdev.io/pandocs/Window.html#window-rendering-criteria
fn startLine(self: *Ppu) void {
    if (self.line == ScreenHeight) {
        // VBlank, the next frame starts over
        self.wy_matched = false;
        self.window_line = 0;
    } else if (self.line < ScreenHeight and self.mmu.mem[IO.WY] == self.line) {
        self.wy_matched = true;
    }
}

/// WX, if the window's drawn on this line: it's enabled, WY has matched this frame, and WX is on
/// screen. On a DMG LCDC.0 blanks the window but it's still fetched, so it still counts.
fn windowOnLine(self: *const Ppu) ?u8 {
    const wx = self.mmu.mem[IO.WX];
    if (self.mmu.mem[IO.LCDC] & LCDC.WINDOW_ENABLE == 0 or !self.wy_matched or wx > 166) return null;
    return wx;
}

/// How far into the window's line pixel `x` of the screen is. The window's left edge is at WX - 7,
/// and at WX = 0 it also loses the SCX % 8 pixels that are thrown away at the start of the line.
fn windowColumn(self: *const Ppu, wx: u8, x: i16) i16 {
    const thrown_away: u8 = if (wx == 0) self.mmu.mem[IO.SCX] & 0x07 else 0;
    return x + 7 - wx + thrown_away;
}

/// A BG or window tile, along this line
const LineTile = struct {
    window: bool,
    index: i16,
    column: u3, // of the pixel in it
};

/// The BG or window tile pixel `x` of the screen comes from, on this line
fn tileAt(self: *const Ppu, x: i16) LineTile {
    if (self.window_x) |wx| {
        if (x >= @as(i16, wx) - 7) {
            const column = self.windowColumn(wx, x);
            return .{ .window = true, .index = @divFloor(column, 8), .column = @intCast(@mod(column, 8)) };
        }
    }
    const bg_x = x + self.mmu.mem[IO.SCX];
    return .{ .window = false, .index = @divFloor(bg_x, 8), .column = @intCast(@mod(bg_x, 8)) };
}

/// The OAM scan: the first 10 objects on this line, in OAM order, then sorted into the order
/// they're drawn in, left to right (OAM order breaks ties).
/// https://gbdev.io/pandocs/OAM.html#selection-priority
fn scanOam(self: *Ppu) void {
    self.sprite_count = 0;
    // there's no OAM scan on the first line after switching on, and while DMA has OAM busy
    // every object reads as being off screen
    if (self.lcd_just_on or self.mmu.dma.isCopying()) return;

    const oam, _ = Region.oam.range();
    const height = self.spriteHeight();
    for (0..40) |i| {
        const sprite: Sprite = @bitCast(self.mmu.mem[oam + i * 4 ..][0..4].*);
        const top = @as(i16, sprite.y) - 16;
        if (self.line < top or self.line >= top + height) continue;
        self.sprites[self.sprite_count] = sprite;
        self.sprite_count += 1;
        if (self.sprite_count == SpritesPerLine) break;
    }

    // a stable sort, so objects at the same X stay in OAM order
    std.sort.insertion(Sprite, self.sprites[0..self.sprite_count], {}, struct {
        fn leftOf(_: void, a: Sprite, b: Sprite) bool {
            return a.x < b.x;
        }
    }.leftOf);
}

fn spriteHeight(self: *const Ppu) u8 {
    return if (self.mmu.mem[IO.LCDC] & LCDC.OBJ_SIZE != 0) 16 else 8;
}

/// How long drawing this line takes: 172 dots, plus SCX % 8 for the pixels thrown away at the
/// start, plus 6 for the window, plus 6 to 11 for each object fetched.
/// https://gbdev.io/pandocs/Rendering.html#mode-3-length
fn drawingLength(self: *const Ppu) u16 {
    var length: u16 = 172 + (self.mmu.mem[IO.SCX] & 0x07);
    if (self.lcd_just_on) length += 2; // the first line after switching on is 2 dots behind
    if (self.window_x != null) length += 6; // the fetcher starting over on the window
    if (self.mmu.mem[IO.LCDC] & LCDC.OBJ_ENABLE == 0) return length;

    var last_tile: ?LineTile = null;
    for (self.sprites[0..self.sprite_count]) |sprite| {
        if (sprite.x >= ScreenWidth + 8) continue; // never reached, so never fetched

        // The PPU waits for the BG or window tile under the object's leftmost pixel to finish
        // fetching, once per tile. X=0 is all the way off to the left, and waits the longest
        // whatever SCX is.
        const tile: LineTile = if (sprite.x == 0)
            .{ .window = false, .index = std.math.minInt(i16), .column = 0 }
        else
            self.tileAt(@as(i16, sprite.x) - 8);
        const new_tile = if (last_tile) |last| last.window != tile.window or last.index != tile.index else true;
        if (new_tile) {
            length += 5 -| tile.column; // the pixels to its right in the tile, less 2
            last_tile = tile;
        }
        length += 6; // fetching the object's tile
    }
    return length;
}

/// The tile gives a colour *index*, the palette maps each one to an actual shade
/// https://gbdev.io/pandocs/Palettes.html
fn shadeOf(palette: u8, color: u2) Shade {
    return @fromBackingInt(@as(u2, @truncate(palette >> (@as(u3, color) * 2))));
}

fn drawScanline(self: *Ppu, ly: u8) void {
    const lcdc = self.mmu.mem[IO.LCDC];
    // the BG and window's colour indices, objects need them to know whether they're behind
    var bg_colors: [ScreenWidth]u2 = @splat(0);

    if (lcdc & LCDC.BG_WINDOW_ENABLE != 0) {
        const scx = self.mmu.mem[IO.SCX];
        const bg_y = self.mmu.mem[IO.SCY] +% ly;
        const bg_map = if (lcdc & LCDC.BG_TILE_MAP != 0) VRAM.TILE_MAP_1 else VRAM.TILE_MAP_0;
        for (&bg_colors, 0..) |*color, x| {
            color.* = self.mapPixel(bg_map, @as(u8, @intCast(x)) +% scx, bg_y);
        }

        // the window covers the BG from its left edge to the end of the line
        if (self.window_x) |wx| {
            const window_map = if (lcdc & LCDC.WINDOW_TILEMAP != 0) VRAM.TILE_MAP_1 else VRAM.TILE_MAP_0;
            const left = wx -| 7;
            for (bg_colors[left..], left..) |*color, x| {
                const column = self.windowColumn(wx, @intCast(x));
                color.* = self.mapPixel(window_map, @intCast(column), self.window_line);
            }
        }

        const bgp = self.mmu.mem[IO.BGP];
        for (bg_colors, &self.framebuffer[ly]) |color, *shade| shade.* = shadeOf(bgp, color);
    } else {
        // on a DMG the BG and window go blank, objects still show
        // https://gbdev.io/pandocs/LCDC.html#non-cgb-mode-dmg-sgb-and-cgb-in-compatibility-mode-bg-and-window-display
        @memset(&self.framebuffer[ly], .white);
    }

    if (lcdc & LCDC.OBJ_ENABLE != 0) {
        self.drawSprites(ly, &bg_colors);
    }

    // the window carries on from its next line wherever it's drawn next, however many lines later
    if (self.window_x != null) self.window_line +%= 1;
}

/// The colour index at (x, y) of the 256x256 picture a tile map makes. The BG and the window
/// share their tiles, at 8000-8FFF or 8800-97FF.
/// https://gbdev.io/pandocs/Tile_Maps.html
fn mapPixel(self: *const Ppu, map: u16, x: u8, y: u8) u2 {
    // straight from VRAM, the CPU's locked out of it while the PPU draws but the PPU isn't
    const tile_id = self.mmu.mem[map + @as(u16, y / 8) * 32 + x / 8];
    const tile = if (self.mmu.mem[IO.LCDC] & LCDC.BG_WINDOW_TILES != 0)
        VRAM.TILE_BLOCK_0 + @as(u16, tile_id) * 16
    else
        // tile IDs are signed from 9000: 0-127 are at 9000-97FF and 128-255 at 8800-8FFF
        VRAM.TILE_BLOCK_1 + @as(u16, tile_id ^ 0x80) * 16;
    return self.tilePixel(tile + (y % 8) * 2, @intCast(x % 8));
}

/// The colour index of a pixel in one row of a tile, which is 2 bytes: the colour index's low
/// bits then its high bits, with the leftmost pixel in bit 7.
/// https://gbdev.io/pandocs/Tile_Data.html
fn tilePixel(self: *const Ppu, row: u16, column: u3) u2 {
    const bit = 7 - column;
    const lo: u2 = @truncate(self.mmu.mem[row] >> bit);
    const hi: u2 = @truncate(self.mmu.mem[row + 1] >> bit);
    return (hi & 1) << 1 | (lo & 1);
}

/// For each pixel the first object in drawing order with a colour there wins. Only then is its
/// "behind BG" flag looked at, so it can hide objects under it behind the BG too.
/// https://gbdev.io/pandocs/OAM.html#drawing-priority
fn drawSprites(self: *Ppu, ly: u8, bg_colors: *const [ScreenWidth]u2) void {
    const height = self.spriteHeight();
    for (0..ScreenWidth) |screen_x| {
        for (self.sprites[0..self.sprite_count]) |sprite| {
            const column = @as(i16, @intCast(screen_x)) + 8 - sprite.x;
            if (column < 0 or column >= 8) continue;
            const row = @as(i16, ly) + 16 - sprite.y;
            if (row < 0 or row >= height) continue;

            const color = self.spritePixel(sprite, @intCast(column), @intCast(row), height);
            if (color == 0) continue; // see-through, an object under it might show

            if (!(sprite.flags.behind_bg and bg_colors[screen_x] != 0)) {
                const palette = self.mmu.mem[if (sprite.flags.palette == 0) IO.OBP0 else IO.OBP1];
                self.framebuffer[ly][screen_x] = shadeOf(palette, color);
            }
            break;
        }
    }
}

/// The colour index of one of an object's pixels. Object tiles always use 8000-8FFF, and a
/// 16 high object is 2 tiles with bit 0 of its tile number ignored.
fn spritePixel(self: *const Ppu, sprite: Sprite, column: u3, row: u4, height: u8) u2 {
    const y = if (sprite.flags.y_flip) @as(u4, @intCast(height - 1)) - row else row;
    const x = if (sprite.flags.x_flip) 7 - column else column;
    const tile: u8 = if (height == 16) (sprite.tile_id & 0xFE) | (y >> 3) else sprite.tile_id;
    return self.tilePixel(VRAM.TILE_BLOCK_0 + @as(u16, tile) * 16 + @as(u16, y & 7) * 2, x);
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
    try testing.expectEqual(172 + 2, ppu.mode3_length); // 2 dots behind the lines after it

    // and it's still a whole line long, though LY gets to 1 4 dots early
    while (mmu.read(IO.LY) == 0) : (dots += 4) ppu.tick(4);
    try testing.expectEqual(452, dots);
    try testing.expectEqual(MODE.HBLANK, modeOf(&mmu));
    ppu.tick(4);
    try testing.expectEqual(MODE.OAM, modeOf(&mmu));
}

test "LY reads 153 for one M-cycle, then 0 for all of line 153, but LYC=153 matches a bit later" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    var ppu = try Ppu.init(&mmu);

    mmu.write(IO.LCDC, LCDC.PPU_ENABLE);
    mmu.write(IO.LYC, 153);
    while (mmu.read(IO.LY) != 153) ppu.tick(4);
    try testing.expectEqual(152, ppu.line); // LY goes up 4 dots before the line does
    try testing.expect(mmu.read(IO.STAT) & STAT.LYC_LY_EQUAL == 0); // and isn't compared meanwhile

    ppu.tick(4);
    try testing.expectEqual(153, ppu.line);
    try testing.expectEqual(0, mmu.read(IO.LY));
    try testing.expect(mmu.read(IO.STAT) & STAT.LYC_LY_EQUAL != 0);
    ppu.tick(4);
    try testing.expect(mmu.read(IO.STAT) & STAT.LYC_LY_EQUAL == 0);
    try testing.expectEqual(MODE.VBLANK, modeOf(&mmu));

    // VBlank's last M-cycle reads as mode 0, like the end of any line before a visible one
    while (ppu.dot < TicksPerScanline - 4) ppu.tick(4);
    try testing.expectEqual(MODE.HBLANK, modeOf(&mmu));
    ppu.tick(4);
    try testing.expectEqual(0, ppu.line);
    try testing.expectEqual(MODE.OAM, modeOf(&mmu));
}

/// LCD on with the BG on tile 0 (blank), objects on, and the identity palette in BGP and OBP0
fn testPpu(mmu: *Mmu) !Ppu {
    const ppu = try Ppu.init(mmu);
    mmu.mem[IO.LCDC] = LCDC.PPU_ENABLE | LCDC.BG_WINDOW_TILES | LCDC.BG_WINDOW_ENABLE | LCDC.OBJ_ENABLE;
    mmu.mem[IO.BGP] = 0b11_10_01_00;
    mmu.mem[IO.OBP0] = 0b11_10_01_00;
    mmu.mem[IO.OBP1] = 0b00_01_10_11; // the other way round
    return ppu;
}

/// Every row of `tile` is `lo`/`hi`
fn writeTile(mmu: *Mmu, tile: u8, lo: u8, hi: u8) void {
    for (0..8) |row| {
        mmu.mem[0x8000 + @as(usize, tile) * 16 + row * 2 ..][0..2].* = .{ lo, hi };
    }
}

fn writeSprite(mmu: *Mmu, index: usize, y: u8, x: u8, tile: u8, flags: u8) void {
    mmu.mem[0xFE00 + index * 4 ..][0..4].* = .{ y, x, tile, flags };
}

fn drawLine(ppu: *Ppu, line: u8) void {
    while (!(ppu.line == line and modeOf(ppu.mmu) == MODE.HBLANK)) ppu.tick(4);
}

const HalfTile = 1; // colour 1 on the left half, see-through on the right
const SolidTile = 2; // colour 3

test "objects are drawn with their palette, colour 0 is see-through, and they flip" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    var ppu = try testPpu(&mmu);
    writeTile(&mmu, HalfTile, 0xF0, 0x00);
    writeSprite(&mmu, 0, 17, 8, HalfTile, 0); // line 1, x 0
    writeSprite(&mmu, 1, 17, 24, HalfTile, 0x20 | 0x10); // x 16, flipped, OBP1

    drawLine(&ppu, 1);
    const line = ppu.framebuffer[1];
    try testing.expectEqual(.light, line[0]);
    try testing.expectEqual(.white, line[4]); // the BG
    try testing.expectEqual(.white, line[16]);
    try testing.expectEqual(.dark, line[20]); // OBP1 has colour 1 as dark
}

test "the leftmost object wins, OAM order breaks ties, and one behind the BG hides those under it" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    var ppu = try testPpu(&mmu);
    writeTile(&mmu, HalfTile, 0xF0, 0x00);
    writeTile(&mmu, SolidTile, 0xFF, 0xFF);
    writeTile(&mmu, 3, 0xFF, 0x00); // a light BG tile at x 64-71
    mmu.mem[0x9808] = 3;

    writeSprite(&mmu, 0, 17, 10, SolidTile, 0);
    writeSprite(&mmu, 1, 17, 8, HalfTile, 0); // further left, so on top where it isn't see-through
    writeSprite(&mmu, 2, 17, 40, SolidTile, 0);
    writeSprite(&mmu, 3, 17, 40, HalfTile, 0x10); // same X, later in OAM
    writeSprite(&mmu, 4, 17, 72, SolidTile, 0x80); // behind the BG
    writeSprite(&mmu, 5, 17, 72, SolidTile, 0);

    drawLine(&ppu, 1);
    const line = ppu.framebuffer[1];
    try testing.expectEqual(.light, line[2]);
    try testing.expectEqual(.black, line[5]);
    try testing.expectEqual(.black, line[33]);
    try testing.expectEqual(.light, line[65]);
}

test "only the first 10 objects on a line are drawn" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    var ppu = try testPpu(&mmu);
    writeTile(&mmu, SolidTile, 0xFF, 0xFF);
    for (0..11) |i| writeSprite(&mmu, i, 17, @intCast(8 + 8 * i), SolidTile, 0);

    drawLine(&ppu, 1);
    try testing.expectEqual(.black, ppu.framebuffer[1][79]);
    try testing.expectEqual(.white, ppu.framebuffer[1][80]);
}

test "objects make drawing take longer, more so at the start of a BG tile" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    var ppu = try testPpu(&mmu);
    ppu.line = 1;

    // each object waits for its BG tile (once per tile), and then fetches its own
    writeSprite(&mmu, 0, 17, 8, HalfTile, 0); // at the start of a tile: 5 + 6
    ppu.scanOam();
    try testing.expectEqual(172 + 11, ppu.drawingLength());

    writeSprite(&mmu, 1, 17, 12, HalfTile, 0); // the same tile again: 6
    ppu.scanOam();
    try testing.expectEqual(172 + 11 + 6, ppu.drawingLength());

    writeSprite(&mmu, 2, 17, 0, HalfTile, 0); // all the way off to the left: 5 + 6
    ppu.scanOam();
    try testing.expectEqual(172 + 11 + 11 + 6, ppu.drawingLength());
}

/// The window on at WX, from the 9C00 map, with every tile on window lines 0-7 colour 1 and every
/// one on 8-15 colour 3
fn testWindow(mmu: *Mmu, wx: u8, wy: u8) void {
    writeTile(mmu, LightTile, 0xFF, 0x00);
    writeTile(mmu, SolidTile, 0xFF, 0xFF);
    @memset(mmu.mem[VRAM.TILE_MAP_1..][0..32], LightTile);
    @memset(mmu.mem[VRAM.TILE_MAP_1 + 32 ..][0..32], SolidTile);
    mmu.mem[IO.LCDC] |= LCDC.WINDOW_ENABLE | LCDC.WINDOW_TILEMAP;
    mmu.mem[IO.WX] = wx;
    mmu.mem[IO.WY] = wy;
}

const LightTile = 3; // colour 1

test "the window starts at WX - 7, and its line counter only goes up on lines it's drawn on" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    var ppu = try testPpu(&mmu);
    testWindow(&mmu, 7 + 100, 2);

    drawLine(&ppu, 9); // window lines 0-7
    try testing.expectEqual(.white, ppu.framebuffer[1][100]);
    try testing.expectEqual(.white, ppu.framebuffer[9][99]);
    try testing.expectEqual(.light, ppu.framebuffer[9][100]);

    // hidden for 10 lines, then it carries on from window line 8
    mmu.mem[IO.WX] = 200;
    drawLine(&ppu, 19);
    try testing.expectEqual(.white, ppu.framebuffer[19][100]);
    mmu.mem[IO.WX] = 7;
    drawLine(&ppu, 20);
    try testing.expectEqual(.black, ppu.framebuffer[20][0]);
}

test "once WY has matched LY the window shows for the rest of the frame, and not the next" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    var ppu = try testPpu(&mmu);
    testWindow(&mmu, 7, 5);

    drawLine(&ppu, 4);
    try testing.expectEqual(.white, ppu.framebuffer[4][0]);
    drawLine(&ppu, 5);
    try testing.expectEqual(.light, ppu.framebuffer[5][0]);
    mmu.mem[IO.WY] = 100;
    drawLine(&ppu, 6);
    try testing.expectEqual(.light, ppu.framebuffer[6][0]);

    while (ppu.line != 0) ppu.tick(4);
    drawLine(&ppu, 6);
    try testing.expectEqual(.white, ppu.framebuffer[6][0]);
}

test "the window makes drawing take longer, and objects on it wait for its tiles" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    var ppu = try testPpu(&mmu);
    ppu.line = 1;
    writeSprite(&mmu, 0, 17, 8 + 3, HalfTile, 0); // x 3, 3 pixels into a BG tile: 2 + 6
    ppu.scanOam();
    try testing.expectEqual(172 + 8, ppu.drawingLength());

    ppu.window_x = 7 + 3; // the start of the window's first tile: 6, then 5 + 6
    try testing.expectEqual(172 + 6 + 11, ppu.drawingLength());
}
