const std = @import("std");

const Mmu = @import("./memory.zig").Mmu;
const IO = @import("./memory.zig").IO;
const Interrupt = @import("./memory.zig").Interrupt;
const Region = @import("./memory.zig").Region;

const TicksPerOAM = 80;
const TicksPerScanline = 456;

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
    const INTERRUPTS: u8 = LYC_IRQ | OAM_IRQ | VBLANK_IRQ | HBLANK_IRQ;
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

/// What's in VRAM, in address order: 384 tiles in 3 blocks of 128, then 2 maps of 32 x 32 tiles
/// https://gbdev.io/pandocs/Tile_Data.html
/// https://gbdev.io/pandocs/Tile_Maps.html
const Vram = enum {
    /// objects' tiles, and the BG's and window's numbered from 8000 (aka unsigned addressing)
    tile_block_0,
    /// shared by both ways of numbering the BG's and window's
    tile_block_1,
    /// the BG's and window's numbered from 9000 (aka signed addressing)
    tile_block_2,
    tile_map_0,
    tile_map_1,

    /// First and last address
    fn range(self: Vram) struct { u16, u16 } {
        return switch (self) {
            .tile_block_0 => .{ 0x8000, 0x87FF },
            .tile_block_1 => .{ 0x8800, 0x8FFF },
            .tile_block_2 => .{ 0x9000, 0x97FF },
            .tile_map_0 => .{ 0x9800, 0x9BFF },
            .tile_map_1 => .{ 0x9C00, 0x9FFF },
        };
    }

    // they follow on from each other and fill VRAM
    comptime {
        const vram_start, const vram_end = Region.vram.range();
        var next: usize = vram_start;
        for (std.enums.values(Vram)) |part| {
            const first, const last = part.range();
            std.debug.assert(first == next and last >= first);
            next = @as(usize, last) + 1;
        }
        std.debug.assert(next == @as(usize, vram_end) + 1);
    }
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

/// An object the OAM scan found, and where it is in OAM
const LineSprite = struct { sprite: Sprite, index: u8 };

/// Mode 3: pixels go out to the LCD one per dot. The fetcher reads a row of 8 BG or window pixels
/// into the BG FIFO, objects are mixed into their own FIFO, and the two are popped together.
/// Registers are read as each of those happens, so changing them mid-line shows mid-line.
/// https://gbdev.io/pandocs/pixel_fifo.html
const Drawing = struct {
    fetcher: Fetcher = .{ .dummy = true },
    bg: BgFifo = .{},
    obj: ObjFifo = .{},
    delay: u8, // dots before it starts
    dots: u16 = 0, // since it started
    fine_scroll: u3 = 0, // SCX % 8, read with the first fetch
    scroll: u3 = 0, // pixels thrown away for the fine scroll so far
    scrolled: bool = false, // and it's done
    discard: u8 = 0, // window pixels still to throw away, when its left edge is off screen
    lcd_x: u8 = 0, // the next pixel to go out
    held_up: bool = false, // the first pixel's been held up, by the fine scroll or an object
    window: bool = false, // it's switched to the window
    window_started: bool = false, // at some point this line
    window_wx: u8 = 0, // WX when it did
    wx_matched: bool = false, // the window's left edge was here last dot
    extra_pending: bool = false, // an extra pixel's waiting for the BG FIFO to have pixels
    window_row: u8 = 0,
    next_sprite: u8 = 0, // into the objects the OAM scan found
    sprite_fetch: ?SpriteFetch = null,
    sprite_row: ?struct { sprite: Sprite, low: u8 } = null, // fetched but for its high byte
    waited_tile: ?LineTile = null, // the last BG or window tile an object waited for
    done: bool = false,

    /// The pixels the fine scroll has still to throw away at the start of the line
    fn scrollLeft(self: *const Drawing) u3 {
        return if (self.scrolled) 0 else self.fine_scroll - self.scroll;
    }

    /// Where the pixel at the front of the FIFOs goes on screen, negative if it's thrown away
    fn pixelX(self: *const Drawing) i16 {
        return @as(i16, self.lcd_x) - self.discard - self.scrollLeft();
    }
};

/// Fetches a row of 8 BG or window pixels: the tile number from the tile map, then the row's 2
/// bytes of tile data, 2 dots each. The row's pushed once the BG FIFO is empty.
const Fetcher = struct {
    step: enum { tile, low, high, push } = .tile,
    second_dot: bool = false,
    // The line's first fetch is done twice. The first lot of tile data is thrown away, and the
    // second time round it has the tile number already.
    dummy: bool = false,
    have_tile: bool = false,
    window: bool = false,
    x: u8 = 0, // tiles pushed so far, along the BG or the window
    tile_id: u8 = 0,
    low: u8 = 0,
    high: u8 = 0,
};

/// On a DMG BG pixels are only colour indices, so the FIFO's just a row of tile data
const BgFifo = struct {
    low: u8 = 0,
    high: u8 = 0,
    len: u4 = 0,

    fn pop(self: *BgFifo) u2 {
        const color = colorAt(self.low, self.high, 7);
        self.low <<= 1;
        self.high <<= 1;
        self.len -= 1;
        return color;
    }
};

/// The object FIFO is always 8 pixels, see-through where there's no object. As rows of bits like
/// the BG's, leftmost pixel in bit 7.
const ObjFifo = struct {
    low: u8 = 0,
    high: u8 = 0,
    palette: u8 = 0, // OBP1
    behind_bg: u8 = 0,

    fn pop(self: *ObjFifo) ObjPixel {
        const pixel: ObjPixel = .{
            .color = colorAt(self.low, self.high, 7),
            .palette = @truncate(self.palette >> 7),
            .behind_bg = self.behind_bg & 0x80 != 0,
        };
        self.low <<= 1;
        self.high <<= 1;
        self.palette <<= 1;
        self.behind_bg <<= 1;
        return pixel;
    }
};

const ObjPixel = struct { color: u2, palette: u1, behind_bg: bool };

/// The registers as the pixel pipeline sees them, see `seeWrites`
const Registers = struct {
    lcdc: u8 = 0,
    scy: u8 = 0,
    scx: u8 = 0,
    bgp: u8 = 0,
    obp0: u8 = 0,
    obp1: u8 = 0,
    wx: u8 = 0,

    fn of(mmu: *const Mmu) Registers {
        const mem = mmu.mem;
        return .{
            .lcdc = mem[IO.LCDC],
            .scy = mem[IO.SCY],
            .scx = mem[IO.SCX],
            .bgp = mem[IO.BGP],
            .obp0 = mem[IO.OBP0],
            .obp1 = mem[IO.OBP1],
            .wx = mem[IO.WX],
        };
    }
};

const SpriteFetch = struct {
    sprite: Sprite,
    index: u8, // in OAM
    wait: u8, // dots left waiting for the BG fetcher
    off_screen: bool, // off the left of the screen
    dots: u8 = 0, // into fetching the object's row
    low: u8 = 0,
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
blank_frame: bool, // the LCD doesn't show the first frame after it's switched on
mode3_length: u16, // drawing takes longer with fine scrolling and objects
sprites: [SpritesPerLine]LineSprite, // OAM scan found these on this line, in drawing order
sprite_count: u8,
scanned: [0xA0]u8, // OAM as the OAM scan read it, a row of 2 objects each M-cycle
scanned_rows: u8, // of this line's OAM scan so far
wy_matched: bool, // WY has equalled LY at the start of a line this frame
window_line: u8, // the window's own line counter, it only goes up on lines the window's drawn on
window_activated: bool, // the window's been switched to this frame
window_x: ?u8, // WX, if the window's drawn on this line
stat_irq: bool, // the STAT interrupt line, it fires on the way up
drawing: ?Drawing, // from the start of mode 3 until the last pixel's gone out
regs: Registers,
regs_sooner: Registers, // the same a dot sooner
framebuffer: [ScreenHeight][ScreenWidth]Shade,

pub fn init(mmu: *Mmu) !Ppu {
    return Ppu{
        .mmu = mmu,
        .line = 0,
        .dot = 0,
        .lcd_just_on = false,
        .blank_frame = false,
        .mode3_length = 172,
        .sprites = undefined,
        .sprite_count = 0,
        .scanned = undefined,
        .scanned_rows = 0,
        .wy_matched = false,
        .window_line = 0,
        .window_activated = false,
        .window_x = null,
        .stat_irq = false,
        .drawing = null,
        .regs = .{},
        .regs_sooner = .{},
        .framebuffer = @splat(@splat(.white)),
    };
}

/// Where the PPU is when the bootrom hands over, for skipping it: 24 dots before the end of
/// line 153, where LY already reads 0. LY goes to 1 120 M-cycles after 0x0100.
pub fn setup(self: *Ppu) void {
    self.line = 153;
    self.dot = TicksPerScanline - 64;

    // the cart's logo from its header, every pixel doubled: a byte is 4 rows of a tile, a nibble
    // to 2 rows, in the low bit plane. Tile 0 stays blank.
    const vram = Region.vram.slice(self.mmu.mem);
    for (0..LogoSize) |i| {
        const byte = self.mmu.read(@intCast(LogoAddress + i));
        for ([_]u4{ @truncate(byte >> 4), @truncate(byte) }, 0..) |nibble, half| {
            const row = doubledPixels(nibble);
            vram[0x10 + i * 8 + half * 4] = row;
            vram[0x10 + i * 8 + half * 4 + 2] = row;
        }
    }
    for (Trademark, 0..) |row, i| vram[@as(usize, TrademarkTile) * 16 + i * 2] = row;

    // in two rows of 12 in the middle of the BG map, the ® at the top right
    const map = 0x1800;
    for (0..12) |i| {
        vram[map + 8 * 32 + 4 + i] = @intCast(1 + i);
        vram[map + 9 * 32 + 4 + i] = @intCast(13 + i);
    }
    vram[map + 8 * 32 + 16] = TrademarkTile;
}

/// The logo in the cart's header
const LogoAddress = 0x0104;
const LogoSize = 0x30;

/// The bootrom's trademark, it puts it after the logo's 24 tiles
const Trademark = [8]u8{ 0x3C, 0x42, 0xB9, 0xA5, 0xB9, 0xA5, 0x42, 0x3C };
const TrademarkTile = 0x19;

/// 4 pixels of a row of the logo, each twice as wide
fn doubledPixels(nibble: u4) u8 {
    var row: u8 = 0;
    for (0..4) |bit| {
        if (nibble & (@as(u4, 0b1000) >> @intCast(bit)) != 0) row |= @as(u8, 0b11000000) >> @intCast(bit * 2);
    }
    return row;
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
        // switched off the screen goes blank, and stays blank for the first frame back on
        // https://gbdev.io/pandocs/LCDC.html#lcdc7--lcd-enable
        if (!self.lcd_just_on) self.framebuffer = @splat(@splat(.white));
        self.blank_frame = true;
        self.lcd_just_on = true;
        self.mmu.stat_written = false; // nothing's watching
        self.mmu.oam_scan_row = null;
        self.wy_matched = false;
        self.window_line = 0;
        self.window_activated = false;
        self.drawing = null;
        return;
    }

    // A write to STAT or LYC can set off the STAT interrupt straight away. On a DMG the write to
    // STAT starts with all 4 sources picked, so it can for whatever's going on.
    // https://gbdev.io/pandocs/STAT.html#spurious-stat-interrupts
    const picked = self.mmu.mem[IO.STAT] & STAT.INTERRUPTS;
    self.raiseStatInterrupt(if (self.mmu.stat_written) STAT.INTERRUPTS else picked);
    self.mmu.stat_written = false;
    if (self.dot == 0) self.startLine();
    const before = self.dot;
    const written = Registers.of(self.mmu);
    if (self.drawing == null) {
        self.regs = written;
        self.regs_sooner = written;
        self.dot += @intCast(cpu_ticks);
    } else for (0..cpu_ticks) |i| {
        self.seeWrites(written, i);
        if (self.drawing != null) self.drawDot();
        self.dot += 1;
    }
    if (before < TicksPerOAM and self.dot >= TicksPerOAM and self.line < ScreenHeight) self.startDrawing();
    if (self.dot >= TicksPerScanline) {
        self.dot -= TicksPerScanline;
        self.line = if (self.line == 153) 0 else self.line + 1;
        self.lcd_just_on = false;
        self.drawing = null; // whatever's left of the line isn't drawn
    }

    // The OAM scan reads OAM a row of 2 objects each M-cycle, starting with the M-cycle before the
    // line, so it's read the last of its 20 rows an M-cycle before it's done. See `Mmu.corruptOam`.
    const scanning = self.line < ScreenHeight and self.dot < TicksPerOAM - 4 and !self.lcd_just_on;
    self.mmu.oam_scan_row = if (scanning) @intCast(self.dot / 4 + 1) else null;
    if (self.mmu.oam_scan_row) |row| {
        if (row == 1) self.scanRow(0); // the M-cycle before the line, near enough
        self.scanRow(row);
    }

    const status = self.mmu.mem[IO.STAT];
    const old_mode = status & STAT.PPU_MODE;
    const mode = self.modeAt(self.dot);
    if (mode != old_mode and mode == MODE.VBLANK) {
        self.mmu.mem[IO.IF] |= Interrupt.vblank.bit();
    }

    self.mmu.mem[IO.LY] = self.currentLy();
    const lyc_equal = self.lycEqualAt(self.dot);

    self.raiseStatInterrupt(status & STAT.INTERRUPTS);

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

/// The pixel pipeline sees the CPU's writes `dot` dots into the M-cycle after them, halfway through.
/// On a DMG a palette write shows as the old and new values ORed together for the dot before, and
/// WX is seen a dot later than the rest.
fn seeWrites(self: *Ppu, written: Registers, dot: usize) void {
    switch (dot) {
        1 => {
            self.regs_sooner = written;
            self.regs.bgp |= written.bgp;
            self.regs.obp0 |= written.obp0;
            self.regs.obp1 |= written.obp1;
        },
        2 => {
            const wx = self.regs.wx;
            self.regs = written;
            self.regs.wx = wx;
        },
        3 => self.regs.wx = written.wx,
        else => {},
    }
}

/// STAT reads mode 0 3 dots before drawing's actually done, which is when the HBlank interrupt
/// goes off
const ModeFlagEarly = 3;

fn drawingEnd(self: *const Ppu) u16 {
    return TicksPerOAM + self.mode3_length;
}

/// The CPU sees the STAT interrupt line 2 dots into the next M-cycle, but a halted one only at the
/// end of this one, so for it an interrupt from the next 2 dots has to wait.
fn raiseStatInterrupt(self: *Ppu, picked: u8) void {
    const stat_irq = self.statLine(self.dot + 2, picked);
    if (stat_irq and !self.stat_irq) {
        self.mmu.mem[IO.IF] |= Interrupt.lcd.bit();
        if (!self.statLine(self.dot, picked)) self.mmu.if_lookahead |= Interrupt.lcd.bit();
    }
    self.stat_irq = stat_irq;
}

/// The STAT interrupt line at `dot` of this line, with the sources `picked` from STAT. It goes off
/// when any of them becomes true, while none of them were, so one that stays true blocks the
/// others.
/// https://gbdev.io/pandocs/Interrupt_Sources.html#int-48--stat-interrupt
fn statLine(self: *const Ppu, dot: u16, picked: u8) bool {
    const mode = self.modeAt(dot);
    // The OAM one is only a blip as the OAM scan starts, 2 dots before the line apart from line 0,
    // and as VBlank starts too. HBlank only starts once drawing's done, so the first line after
    // switching on, though it starts in mode 0, doesn't set it off until then.
    const oam = (self.line < ScreenHeight and dot >= TicksPerScanline - 2) or
        (self.line == 0 and !self.lcd_just_on and dot < 4);
    const hblank = mode == MODE.HBLANK and dot >= self.drawingEnd();
    return (self.lycEqualAt(dot) and picked & STAT.LYC_IRQ != 0) or
        (oam and picked & STAT.OAM_IRQ != 0) or
        (mode == MODE.VBLANK and picked & STAT.VBLANK_IRQ != 0) or
        (hblank and picked & STAT.HBLANK_IRQ != 0);
}

fn modeAt(self: *const Ppu, dot: u16) u8 {
    if (self.line >= ScreenHeight) return MODE.VBLANK;
    if (dot < TicksPerOAM) return if (self.lcd_just_on) MODE.HBLANK else MODE.OAM;
    if (dot < self.drawingEnd() - ModeFlagEarly) return MODE.DRAW;
    return MODE.HBLANK;
}

fn lycEqualAt(self: *const Ppu, dot: u16) bool {
    const ly = self.comparedLy(dot) orelse return false;
    return ly == self.mmu.mem[IO.LYC];
}

/// LY goes up 4 dots before the line ends. 153 only shows for those 4 dots, LY reads 0 from the
/// start of line 153.
fn currentLy(self: *const Ppu) u8 {
    if (self.line == 153) return 0;
    if (self.dot >= TicksPerScanline - 4) return self.line + 1;
    return self.line;
}

/// What LYC is compared with: nothing while LY changes, and on line 153 it's still 153 for the
/// first 4 dots although LY reads 0 by then, then nothing for another 4
fn comparedLy(self: *const Ppu, dot: u16) ?u8 {
    if (self.line == 153) return if (dot < 4) 153 else if (dot < 8) null else 0;
    if (dot >= TicksPerScanline - 4) return null;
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
        self.window_activated = false;
        self.blank_frame = false;
    } else if (self.line < ScreenHeight and self.mmu.mem[IO.WY] == self.line) {
        self.wy_matched = true;
    }
}

/// WX, if the window's drawn on this line: it's enabled, WY has matched this frame, and WX is on
/// screen. On a DMG LCDC.0 blanks the window but it's still fetched, so it still counts. WX=166
/// would be its last pixel, but on a DMG that's too late and it isn't switched to.
fn windowOnLine(self: *const Ppu) ?u8 {
    const wx = self.mmu.mem[IO.WX];
    if (self.mmu.mem[IO.LCDC] & LCDC.WINDOW_ENABLE == 0 or !self.wy_matched or wx >= 166) return null;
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
    // there's no OAM scan on the first line after switching on
    if (self.lcd_just_on) return;

    // OAM as it was read during mode 2, if it's been followed
    const oam = if (self.scanned_rows == 20) &self.scanned else self.mmu.oam[0..0xA0];
    const height = self.spriteHeight();
    for (0..40) |i| {
        const sprite: Sprite = @bitCast(oam[i * 4 ..][0..4].*);
        const top = @as(i16, sprite.y) - 16;
        if (self.line < top or self.line >= top + height) continue;
        self.sprites[self.sprite_count] = .{ .sprite = sprite, .index = @intCast(i) };
        self.sprite_count += 1;
        if (self.sprite_count == SpritesPerLine) break;
    }

    // a stable sort, so objects at the same X stay in OAM order
    std.sort.insertion(LineSprite, self.sprites[0..self.sprite_count], {}, struct {
        fn leftOf(_: void, a: LineSprite, b: LineSprite) bool {
            return a.sprite.x < b.sprite.x;
        }
    }.leftOf);
}

/// The OAM scan reads OAM a row at a time, but while DMA's copying it gets DMA's byte instead
fn scanRow(self: *Ppu, row: u8) void {
    const bytes = self.scanned[@as(usize, row) * 8 ..][0..8];
    if (self.mmu.dma.isCopying()) {
        @memset(bytes, self.mmu.dma.copied);
    } else {
        bytes.* = self.mmu.oam[@as(usize, row) * 8 ..][0..8].*;
    }
    self.scanned_rows = row + 1;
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
    if (self.window_x) |wx| {
        // the fetcher starting over on the window, at WX=0 in place of the first BG tile, but then
        // the window's first 7 pixels are thrown away too, and with a fine scroll it's a dot later
        length += if (wx != 0) 6 else if (self.mmu.mem[IO.SCX] & 0x07 == 0) 6 else 7;
    }
    if (self.mmu.mem[IO.LCDC] & LCDC.OBJ_ENABLE == 0) return length;

    var waited_tile: ?LineTile = null;
    for (self.sprites[0..self.sprite_count]) |object| {
        if (object.sprite.x >= ScreenWidth + 8) continue; // never reached, so never fetched
        length += self.spriteWait(object.sprite, &waited_tile) + 6; // then fetching the object's tile
    }
    return length;
}

/// How long an object waits for the BG or window tile under its leftmost pixel to be fetched,
/// once per tile: the pixels to its right in the tile, less 2. X=0 is all the way off to the left,
/// and waits the longest whatever SCX is.
fn spriteWait(self: *const Ppu, sprite: Sprite, waited_tile: *?LineTile) u8 {
    const tile: LineTile = if (sprite.x == 0)
        .{ .window = false, .index = std.math.minInt(i16), .column = 0 }
    else
        self.tileAt(@as(i16, sprite.x) - 8);
    if (waited_tile.*) |last| {
        if (last.window == tile.window and last.index == tile.index) return 0;
    }
    waited_tile.* = tile;
    return 5 -| @as(u8, tile.column);
}

/// The tile gives a colour *index*, the palette maps each one to an actual shade
/// https://gbdev.io/pandocs/Palettes.html
fn shadeOf(palette: u8, color: u2) Shade {
    return @fromBackingInt(@as(u2, @truncate(palette >> (@as(u3, color) * 2))));
}

/// Mode 3 starts, after the OAM scan
fn startDrawing(self: *Ppu) void {
    self.scanOam();
    self.window_x = self.windowOnLine();
    self.mode3_length = self.drawingLength();
    self.drawing = .{ .delay = if (self.lcd_just_on) 2 else 0 };
}

/// One dot of mode 3
fn drawDot(self: *Ppu) void {
    const d = &self.drawing.?;
    if (d.delay > 0) {
        d.delay -= 1;
        return;
    }
    self.pipelineDot(d);
    d.dots += 1;
    if (d.done) self.drawing = null;
}

fn pipelineDot(self: *Ppu, d: *Drawing) void {
    if (d.sprite_row) |row| {
        // an object's high byte is read as its pixels go into the object FIFO
        mixSprite(d, row.sprite, row.low, self.mmu.mem[self.spriteRowAddress(row.sprite) + 1]);
        d.sprite_row = null;
    }
    if (d.sprite_fetch != null and self.fetchSprite(d)) return;
    // objects off the left of the screen come first, as soon as there are pixels
    if (self.spriteReached(d, .off_screen)) |sprite| return self.startSpriteFetch(d, sprite, true);
    var extra_pixel = false;
    // the match with WX lasts into the next dot, in case the window's switched on by then
    const matched = self.wxMatched(d);
    const reached = self.wy_matched and (matched or d.wx_matched);
    d.wx_matched = matched;
    // A colour 0 pixel's pushed in front of the BG FIFO's, if the fetcher's starting on a row, when
    // the window's reached again after WX changed, or on a DMG when it's reached switched off
    // before it's been started on this line, though only once it's been switched to this frame.
    // https://github.com/LIJI32/SameBoy/issues/278#issuecomment-1189712129
    const starting_row = d.fetcher.step == .tile and !d.fetcher.second_dot;
    if (reached and self.regs.lcdc & LCDC.WINDOW_ENABLE != 0) {
        if (!d.window) {
            self.startWindow(d);
            return self.stepFetcher(d);
        }
        if (matched and self.regs.wx != d.window_wx) {
            extra_pixel = starting_row;
            d.window_wx = self.regs.wx;
        }
    } else if (reached and matched and !d.window_started and self.window_activated) {
        // where a tile starts, and at WX=0, before the fine scroll, that's with all 7 pixels of it
        extra_pixel = if (self.regs.wx == 0) d.fine_scroll == 7 else starting_row;
    }
    if (self.spriteReached(d, .here)) |sprite| return self.startSpriteFetch(d, sprite, false);
    // a row the fetcher pushes this dot only goes out from the next
    self.popPixel(d, extra_pixel);
    self.stepFetcher(d);
}

fn startSpriteFetch(self: *Ppu, d: *Drawing, object: LineSprite, off_screen: bool) void {
    d.held_up = true;
    d.sprite_fetch = .{
        .sprite = object.sprite,
        .index = object.index,
        .wait = self.spriteWait(object.sprite, &d.waited_tile),
        .off_screen = off_screen,
    };
    _ = self.fetchSprite(d);
}

/// The first fetch takes 6 dots and is thrown away, the next takes 6 more and the first pixel goes
/// out the dot after: the 12 dots mode 3 always takes on top of the 160 pixels. From then on a row
/// takes 6 dots to fetch, while the 8 before it go out. SCX % 8 is read during the first fetch.
fn stepFetcher(self: *Ppu, d: *Drawing) void {
    const f = &d.fetcher;
    const mem = self.mmu.mem;
    if (f.window and f.step == .tile and f.second_dot and self.regs.lcdc & LCDC.WINDOW_ENABLE == 0) {
        // The window's switched off, so it's back to the BG from this tile, carrying on counting
        // tiles. It can be switched to again, and it'd start over on its next row.
        f.window = false;
        d.window = false;
    }
    if (f.second_dot) switch (f.step) {
        .tile => if (!f.have_tile) {
            f.tile_id = mem[self.tileMapAddress(d)];
        },
        .low => {
            f.low = mem[self.tileRowAddress(d)];
            if (f.dummy) d.fine_scroll = @truncate(self.regs.scx);
        },
        .high => f.high = mem[self.tileRowAddress(d) + 1],
        .push => {},
    };
    if (f.step == .push or (f.step == .high and f.second_dot)) return self.pushRow(d);
    if (f.second_dot) f.step = if (f.step == .tile) .low else .high;
    f.second_dot = !f.second_dot;
}

fn pushRow(self: *const Ppu, d: *Drawing) void {
    const f = d.fetcher;
    if (f.dummy) {
        // the tile number's read again as it finishes, now the fine scroll's known
        d.fetcher = .{ .tile_id = self.mmu.mem[self.tileMapAddress(d)], .have_tile = true };
    } else if (d.bg.len == 0) {
        d.bg = .{ .low = f.low, .high = f.high, .len = 8 };
        d.fetcher = .{ .window = f.window, .x = f.x +% 1 };
    } else {
        d.fetcher.step = .push; // tries again every dot
    }
}

/// Where the fetcher's tile number is. The BG's is SCX / 8 tiles along, wrapping around the map.
/// https://gbdev.io/pandocs/Tile_Maps.html
fn tileMapAddress(self: *const Ppu, d: *const Drawing) u16 {
    const lcdc = self.regs.lcdc;
    if (d.fetcher.window) {
        const map: Vram = if (lcdc & LCDC.WINDOW_TILEMAP != 0) .tile_map_1 else .tile_map_0;
        const map_start, _ = map.range();
        return map_start + @as(u16, d.window_row / 8) * 32 + (d.fetcher.x & 31);
    }
    const map: Vram = if (lcdc & LCDC.BG_TILE_MAP != 0) .tile_map_1 else .tile_map_0;
    const map_start, _ = map.range();
    const y = self.line +% self.regs.scy;
    // SCX / 8 tiles along. It's worked out from SCX as it is now less the fine scroll the line
    // started with, plus the pixel the fetcher's into its tile, so a change to SCX's low bits
    // mid-line can move it a tile.
    const scroll = self.regs.scx +% 1 -% d.fine_scroll;
    return map_start + @as(u16, y / 8) * 32 + ((scroll / 8 +% d.fetcher.x) & 31);
}

/// Where the fetcher's row of tile data is, 2 bytes: the colour indices' low bits then their high
/// bits. The BG and the window share their tiles, at 8000-8FFF or 8800-97FF.
/// https://gbdev.io/pandocs/Tile_Data.html
fn tileRowAddress(self: *const Ppu, d: *const Drawing) u16 {
    const y = if (d.fetcher.window) d.window_row else self.line +% self.regs.scy;
    const tile_id = d.fetcher.tile_id;
    const tile = if (self.regs.lcdc & LCDC.BG_WINDOW_TILES != 0)
        Vram.tile_block_0.range()[0] + @as(u16, tile_id) * 16
    else
        // tile IDs are signed from 9000: 0-127 are at 9000-97FF and 128-255 at 8800-8FFF
        Vram.tile_block_1.range()[0] + @as(u16, tile_id ^ 0x80) * 16;
    return tile + @as(u16, y % 8) * 2;
}

/// The colour index of the pixel in `bit` of a row of tile data, the leftmost pixel's in bit 7
fn colorAt(low: u8, high: u8, bit: u3) u2 {
    const lo: u2 = @truncate(low >> bit & 1);
    const hi: u2 = @truncate(high >> bit & 1);
    return hi << 1 | lo;
}

/// Whether the window's left edge is here: when a counter that's 7 as the first pixel goes out gets
/// to WX. It counts the pixels thrown away for the fine scroll as well, and before those it counts
/// dots. So with WX < 7 the window's left edge is off screen and its first pixels are thrown away,
/// but WX=0 is switched to before the fine scroll.
/// https://gbdev.io/pandocs/Window.html#window-rendering-criteria
fn wxMatched(self: *const Ppu, d: *const Drawing) bool {
    const wx = self.regs.wx;
    const first_pop = 12;
    const counter = if (d.dots < first_pop)
        @as(i16, @intCast(d.dots)) - (first_pop - 7) - d.fine_scroll
    else
        d.pixelX() + 7;
    return switch (wx) {
        // in place of the first BG fetch, and a dot later with any fine scroll
        0 => d.dots == @as(u16, if (d.fine_scroll == 0) 5 else 6),
        1...165 => counter == wx and (d.dots < first_pop or d.bg.len > 0),
        else => false,
    };
}

fn startWindow(self: *Ppu, d: *Drawing) void {
    const wx = self.regs.wx;
    d.window = true;
    d.window_started = true;
    self.window_activated = true;
    d.window_wx = wx;
    // the window carries on from its next row wherever it's drawn next, however many lines later
    d.window_row = self.window_line;
    self.window_line +%= 1;
    d.bg.len = 0;
    d.fetcher = .{ .window = true };
    if (wx == 0) {
        d.discard = 7; // and then the fine scroll
    } else if (wx < 7) {
        d.discard = 7 - wx;
        d.scrolled = true;
    }
}

/// The next object the pixel at the front of the FIFOs has got to the left edge of, if objects are
/// on. They're in drawing order, and those off the left of the screen are got to with the first
/// pixel.
fn spriteReached(self: *const Ppu, d: *Drawing, where: enum { off_screen, here }) ?LineSprite {
    if (d.bg.len == 0) return null;
    const pixel_x = d.pixelX();
    while (d.next_sprite < self.sprite_count) {
        const sprite = self.sprites[d.next_sprite];
        const left = @as(i16, sprite.sprite.x) - 8;
        if (left > pixel_x or (where == .off_screen and left == pixel_x)) return null;
        d.next_sprite += 1;
        // with objects off it's passed by, and stays passed if they're switched back on
        if (self.regs.lcdc & LCDC.OBJ_ENABLE != 0) return sprite;
    }
    return null;
}

/// The object waits for the BG fetcher, which carries on meanwhile, then takes it over for 6 dots
/// to fetch its row. Those off the left of the screen are fetched straight away, and then hold up
/// the BG fetcher for as long as they'd have waited. No pixels go out until it's done, so it
/// returns whether it's used this dot.
fn fetchSprite(self: *Ppu, d: *Drawing) bool {
    const fetch = &d.sprite_fetch.?;
    if (fetch.dots == 6) {
        fetch.wait -= 1;
        if (fetch.wait == 0) d.sprite_fetch = null;
        return true;
    }
    if (!fetch.off_screen and fetch.wait > 0) {
        fetch.wait -= 1;
        self.stepFetcher(d);
        return true;
    }
    // Switching objects off cancels the fetch, though the time it's taken so far stays taken. It
    // sees the switch a dot sooner.
    // https://gbdev.io/pandocs/pixel_fifo.html#object-fetch-canceling
    if (self.regs_sooner.lcdc & LCDC.OBJ_ENABLE == 0) {
        d.sprite_fetch = null;
        return false;
    }
    // the BG fetcher gets to finish reading the high byte it's halfway through
    const fetcher = d.fetcher;
    if (fetch.dots == 0 and fetcher.step == .high and fetcher.second_dot) self.stepFetcher(d);
    fetch.dots += 1;
    switch (fetch.dots) {
        // the tile number and attributes are read from OAM now, or while DMA's copying, its byte
        2 => {
            const dma = &self.mmu.dma;
            const entry = self.mmu.oam[@as(usize, fetch.index) * 4 ..][0..4];
            fetch.sprite.tile_id = if (dma.isCopying()) dma.copied else entry[2];
            fetch.sprite.flags = @bitCast(if (dma.isCopying()) dma.copied else entry[3]);
        },
        4 => fetch.low = self.mmu.mem[self.spriteRowAddress(fetch.sprite)],
        6 => if (fetch.off_screen) {
            mixSprite(d, fetch.sprite, fetch.low, self.mmu.mem[self.spriteRowAddress(fetch.sprite) + 1]);
            if (fetch.wait == 0) d.sprite_fetch = null;
        } else {
            d.sprite_row = .{ .sprite = fetch.sprite, .low = fetch.low };
            d.sprite_fetch = null;
        },
        else => {},
    }
    return true;
}

/// The object's row on this line. Object tiles are always at 8000-8FFF, and a 16 high object is 2
/// tiles with bit 0 of its tile number ignored.
fn spriteRowAddress(self: *const Ppu, sprite: Sprite) u16 {
    const last_row: u4 = if (self.regs.lcdc & LCDC.OBJ_SIZE != 0) 15 else 7;
    const row = @as(u4, @truncate(self.line +% 16 -% sprite.y)) & last_row;
    const y = if (sprite.flags.y_flip) last_row - row else row;
    const tile = if (last_row == 15) (sprite.tile_id & 0xFE) | (y >> 3) else sprite.tile_id;
    return Vram.tile_block_0.range()[0] + @as(u16, tile) * 16 + @as(u16, y & 7) * 2;
}

/// Puts the object's pixels in the object FIFO where there isn't one already. So the first object
/// in drawing order with a colour wins, and only then is its "behind BG" flag looked at, which
/// can hide objects under it behind the BG too.
/// https://gbdev.io/pandocs/OAM.html#drawing-priority
fn mixSprite(d: *Drawing, sprite: Sprite, low: u8, high: u8) void {
    const fifo = &d.obj;
    for (0..8) |i| {
        const slot = @as(i16, sprite.x) - 8 + @as(i16, @intCast(i)) - d.pixelX();
        if (slot < 0 or slot >= 8) continue; // off the left of the screen
        const at = @as(u8, 0x80) >> @intCast(slot);
        if ((fifo.low | fifo.high) & at != 0) continue;
        const color = colorAt(low, high, @intCast(if (sprite.flags.x_flip) i else 7 - i));
        if (color == 0) continue;
        if (color & 1 != 0) fifo.low |= at;
        if (color & 2 != 0) fifo.high |= at;
        if (sprite.flags.palette == 1) fifo.palette |= at;
        if (sprite.flags.behind_bg) fifo.behind_bg |= at;
    }
}

/// The pixels at the front of the FIFOs go out, unless they're being thrown away. An `extra` colour
/// 0 pixel goes in front of the BG FIFO's.
fn popPixel(self: *Ppu, d: *Drawing, extra: bool) void {
    if (d.bg.len == 0) {
        // it goes in front of the first pixels, where the fine scroll can throw it away
        d.extra_pending = d.extra_pending or extra;
        return;
    }
    const inserted = extra or d.extra_pending;
    d.extra_pending = false;
    const color = if (inserted) 0 else d.bg.pop();
    const obj = d.obj.pop();
    if (d.discard > 0) {
        d.discard -= 1;
        return;
    }
    if (d.scrollLeft() > 0) {
        d.scroll +%= 1;
        d.held_up = true;
        return;
    }
    d.scrolled = true;
    // a first pixel that's been held up sees writes a dot sooner, without the palettes' glitch
    const regs = if (d.lcd_x == 0 and d.held_up) self.regs_sooner else self.regs;
    if (!self.blank_frame) self.framebuffer[self.line][d.lcd_x] = pixelShade(regs, color, obj);
    d.lcd_x += 1;
    d.done = d.lcd_x == ScreenWidth;
}

/// Mixes a BG or window pixel with an object pixel, then shades it through its palette
fn pixelShade(regs: Registers, bg_color: u2, obj: ObjPixel) Shade {
    const lcdc = regs.lcdc;
    // on a DMG the BG and window go blank, objects still show
    // https://gbdev.io/pandocs/LCDC.html#non-cgb-mode-dmg-sgb-and-cgb-in-compatibility-mode-bg-and-window-display
    const bg_on = lcdc & LCDC.BG_WINDOW_ENABLE != 0;
    const color = if (bg_on) bg_color else 0;
    if (lcdc & LCDC.OBJ_ENABLE != 0 and obj.color != 0 and !(obj.behind_bg and color != 0)) {
        return shadeOf(if (obj.palette == 0) regs.obp0 else regs.obp1, obj.color);
    }
    return if (bg_on) shadeOf(regs.bgp, color) else .white;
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

test "switching on doesn't set off the HBlank interrupt, though the first line starts in mode 0" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    var ppu = try Ppu.init(&mmu);
    mmu.write(IO.STAT, STAT.HBLANK_IRQ);
    ppu.tick(4); // off
    mmu.write(IO.LCDC, LCDC.PPU_ENABLE);

    ppu.tick(4);
    try testing.expectEqual(MODE.HBLANK, modeOf(&mmu));
    try testing.expect(mmu.mem[IO.IF] & Interrupt.lcd.bit() == 0);
    while (modeOf(&mmu) != MODE.DRAW) ppu.tick(4);
    while (modeOf(&mmu) == MODE.DRAW) ppu.tick(4);
    while (ppu.dot < ppu.drawingEnd()) ppu.tick(4);
    try testing.expect(mmu.mem[IO.IF] & Interrupt.lcd.bit() != 0); // once drawing's done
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
        const tiles, _ = Vram.tile_block_0.range();
        mmu.mem[tiles + @as(usize, tile) * 16 + row * 2 ..][0..2].* = .{ lo, hi };
    }
}

fn writeSprite(mmu: *Mmu, index: usize, y: u8, x: u8, tile: u8, flags: u8) void {
    mmu.mem[0xFE00 + index * 4 ..][0..4].* = .{ y, x, tile, flags };
}

fn drawLine(ppu: *Ppu, line: u8) void {
    while (!(ppu.line == line and modeOf(ppu.mmu) == MODE.HBLANK and ppu.drawing == null)) ppu.tick(4);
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
    const map, _ = Vram.tile_map_1.range();
    @memset(mmu.mem[map..][0..32], LightTile);
    @memset(mmu.mem[map + 32 ..][0..32], SolidTile);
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

/// Runs mode 3 of `line` a dot at a time, returning how many dots it took to get the last pixel out
fn drawingDots(ppu: *Ppu, line: u8) u16 {
    ppu.line = line;
    ppu.dot = TicksPerOAM;
    ppu.startDrawing();
    while (ppu.drawing != null) testDot(ppu);
    return ppu.dot - TicksPerOAM;
}

/// A dot of mode 3, with the pipeline seeing the registers straight away
fn testDot(ppu: *Ppu) void {
    ppu.regs = .of(ppu.mmu);
    ppu.regs_sooner = ppu.regs;
    ppu.drawDot();
    ppu.dot += 1;
}

test "the pixel FIFO takes as long as mode 3 is worked out to" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    var ppu = try testPpu(&mmu);
    mmu.mem[IO.LCDC] |= LCDC.WINDOW_ENABLE;
    ppu.wy_matched = true;

    const layouts = [_][]const u8{
        &.{},
        &.{8}, // at the start of a tile
        &.{ 8, 12 }, // and again in the same tile
        &.{0}, // all the way off to the left
        &.{ 0, 1, 4, 7, 9 }, // partly off to the left
        &.{ 20, 20, 20, 100, 167, 168 }, // on top of each other, and right at the end
        &.{ 10, 20, 30, 40, 50, 60, 70, 80, 90, 100 },
    };
    for (0..8) |scx| {
        mmu.mem[IO.SCX] = @intCast(scx);
        for (layouts) |xs| {
            @memset(mmu.mem[0xFE00..0xFEA0], 0);
            for (xs, 0..) |x, i| writeSprite(&mmu, i, 17, x, 0, 0);
            for ([_]u8{ 0, 3, 6, 7, 50, 165, 166 }) |wx| {
                mmu.mem[IO.WX] = wx;
                const dots = drawingDots(&ppu, 1);
                testing.expectEqual(ppu.mode3_length, dots) catch |err| {
                    std.debug.print("SCX={} WX={} objects at {any}\n", .{ scx, wx, xs });
                    return err;
                };
            }
        }
    }
}

test "the BG palette is read as each pixel goes out, so a change shows mid-line" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    var ppu = try testPpu(&mmu);
    writeTile(&mmu, 0, 0xFF, 0xFF); // the whole BG is colour 3

    ppu.line = 1;
    ppu.dot = TicksPerOAM;
    ppu.startDrawing();
    // with nothing in the way pixel x goes out 12 + x dots into mode 3
    while (ppu.dot < TicksPerOAM + 12 + 40) testDot(&ppu);
    mmu.mem[IO.BGP] = 0; // every colour is white
    while (ppu.drawing != null) testDot(&ppu);

    try testing.expectEqual(.black, ppu.framebuffer[1][39]);
    try testing.expectEqual(.white, ppu.framebuffer[1][40]);
}

test "the fetcher reads SCX as it gets to each tile" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    var ppu = try testPpu(&mmu);
    writeTile(&mmu, SolidTile, 0xFF, 0xFF);
    mmu.mem[Vram.tile_map_0.range()[0] + 32 + 10] = SolidTile; // the 11th tile along

    ppu.line = 8;
    ppu.dot = TicksPerOAM;
    ppu.startDrawing();
    // tile 4 is fetched while tile 3 goes out, 12 + 24 dots in
    while (ppu.dot < TicksPerOAM + 12 + 24) testDot(&ppu);
    mmu.mem[IO.SCX] = 6 * 8; // from here the fetcher's 6 tiles further on
    while (ppu.drawing != null) testDot(&ppu);

    try testing.expectEqual(.white, ppu.framebuffer[8][3 * 8]);
    try testing.expectEqual(.black, ppu.framebuffer[8][4 * 8]); // tile 4 + 6
    try testing.expectEqual(.white, ppu.framebuffer[8][10 * 8]); // not 10 any more
}

test "a palette write reaches the pixels 2 dots into the next M-cycle, both values ORed for the dot before" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    var ppu = try testPpu(&mmu);
    writeTile(&mmu, 0, 0xFF, 0xFF); // the whole BG is colour 3
    mmu.mem[IO.BGP] = 0b01_000000; // light

    // with nothing in the way pixel x goes out 12 + x dots into mode 3
    while (!(ppu.line == 1 and ppu.dot == TicksPerOAM + 12 + 40)) ppu.tick(4);
    mmu.mem[IO.BGP] = 0b10_000000; // dark
    drawLine(&ppu, 1);

    const line = ppu.framebuffer[1];
    try testing.expectEqual(.light, line[40]);
    try testing.expectEqual(.black, line[41]); // 0b01 | 0b10
    try testing.expectEqual(.dark, line[42]);
}

test "an interrupt in the first 2 dots of the next M-cycle is in IF already, but hidden from HALT till then" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    var ppu = try testPpu(&mmu);
    mmu.write(IO.STAT, STAT.HBLANK_IRQ);
    mmu.mem[IO.SCX] = 1; // drawing ends a dot after an M-cycle

    while (!(ppu.line == 1 and ppu.dot >= TicksPerOAM)) ppu.tick(4);
    mmu.mem[IO.IF] = 0;
    while (ppu.dot + 4 < ppu.drawingEnd()) ppu.tick(4);
    try testing.expect(mmu.mem[IO.IF] & Interrupt.lcd.bit() != 0);
    try testing.expect(mmu.if_lookahead & Interrupt.lcd.bit() != 0);
    mmu.tick(); // the next M-cycle
    ppu.tick(4);
    try testing.expectEqual(0, mmu.if_lookahead);
}

test "writing STAT sets off its interrupt in HBlank, but not in the OAM scan, where it's only a blip at the start" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    var ppu = try testPpu(&mmu);

    while (!(ppu.line == 1 and ppu.dot == 40)) ppu.tick(4);
    mmu.mem[IO.IF] = 0;
    mmu.write(IO.STAT, 0); // in the OAM scan
    ppu.tick(4);
    try testing.expectEqual(0, mmu.mem[IO.IF]);

    while (ppu.dot < ppu.drawingEnd() + 4) ppu.tick(4);
    mmu.write(IO.STAT, 0); // in HBlank, even with nothing picked
    ppu.tick(4);
    try testing.expectEqual(Interrupt.lcd.bit(), mmu.mem[IO.IF]);
}

test "switched off the screen goes blank, and the first frame back on isn't shown" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    var ppu = try testPpu(&mmu);
    writeTile(&mmu, 0, 0xFF, 0xFF); // the whole BG is colour 3
    drawLine(&ppu, 1);
    try testing.expectEqual(.black, ppu.framebuffer[1][0]);

    mmu.mem[IO.LCDC] &= ~LCDC.PPU_ENABLE;
    ppu.tick(4);
    try testing.expectEqual(.white, ppu.framebuffer[1][0]);

    mmu.mem[IO.LCDC] |= LCDC.PPU_ENABLE;
    drawLine(&ppu, 1);
    try testing.expectEqual(.white, ppu.framebuffer[1][0]);
    while (ppu.line != 0) ppu.tick(4);
    drawLine(&ppu, 1);
    try testing.expectEqual(.black, ppu.framebuffer[1][0]);
}

test "switching the window off mid-line goes back to the BG from the next tile the fetcher starts" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    var ppu = try testPpu(&mmu);
    testWindow(&mmu, 7, 0); // light, all the way across

    ppu.wy_matched = true;
    ppu.line = 1;
    ppu.dot = TicksPerOAM;
    ppu.startDrawing();
    // with the window from the start pixel x goes out 18 + x dots in, and by pixel 20 the tile at
    // 24-31's been started on
    while (ppu.dot < TicksPerOAM + 18 + 20) testDot(&ppu);
    mmu.mem[IO.LCDC] &= ~LCDC.WINDOW_ENABLE;
    while (ppu.drawing != null) testDot(&ppu);

    try testing.expectEqual(.light, ppu.framebuffer[1][31]);
    try testing.expectEqual(.white, ppu.framebuffer[1][32]); // the BG's tile 0, blank
}

test "on a DMG a switched off window's left edge puts in a colour 0 pixel, once it's been switched to this frame" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    var ppu = try testPpu(&mmu);
    writeTile(&mmu, SolidTile, 0xFF, 0xFF);
    const map, const map_end = Vram.tile_map_0.range();
    @memset(mmu.mem[map .. map_end + 1], SolidTile); // the BG's all black
    mmu.mem[IO.WX] = 39; // its left edge on x 32, where a BG tile starts
    mmu.mem[IO.WY] = 0;

    drawLine(&ppu, 1);
    try testing.expectEqual(.black, ppu.framebuffer[1][32]); // it's not been on, so nothing

    ppu.window_activated = true; // as if it'd been drawn on a line above and switched off since
    drawLine(&ppu, 2);
    try testing.expectEqual(.white, ppu.framebuffer[2][32]);
    try testing.expectEqual(.black, ppu.framebuffer[2][33]); // the rest of the line one pixel on
}
