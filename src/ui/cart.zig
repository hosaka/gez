//! What the cart's header says about it, in a drop-down from its title on the rail.

const std = @import("std");
const cl = @import("zclay");

const Cart = @import("../cart.zig");
const ColorSupport = @import("../cart.zig").CartHeader.ColorSupport;
const Licensee = @import("../cart.zig").CartHeader.Licensee;
const RomBankSize = @import("../mbc.zig").RomBankSize;
const RamBankSize = @import("../mbc.zig").RamBankSize;
const Context = @import("context.zig").Context;
const dropdown = @import("dropdown.zig");
const licensees = @import("licensees.zig");

pub const CartDetails = struct {
    /// what's formatted for the rows, it has to last until the frame's drawn
    text: [256]u8 = undefined,
    used: usize = 0,

    const width = 320;

    pub fn popoverId() cl.ElementId {
        return .ID("CartPopover");
    }

    /// What the drop-down hangs from, round the cart's title on the rail
    pub fn anchorId() cl.ElementId {
        return .ID("CartAnchor");
    }

    pub fn popover(self: *CartDetails, ctx: Context, cart: *const Cart) void {
        self.used = 0;
        const header = cart.header;
        dropdown.open(ctx, popoverId(), anchorId(), cart.title(), width, .left)({
            cl.UI()(.{ .layout = .{ .direction = .top_to_bottom, .sizing = .{ .w = .grow }, .child_gap = 6 } })({
                row(ctx, "Cartridge", header.cart_type.name() orelse self.print("Unknown (${X:0>2})", .{@backingInt(header.cart_type)}));
                row(ctx, "ROM", if (header.romBytes()) |bytes| self.size(bytes, RomBankSize) else self.print("Unknown (${X:0>2})", .{header.rom_size}));
                row(ctx, "RAM", if (cart.mbc == .Mbc2)
                    "512 × 4 bits, in the MBC2"
                else if (header.ramBytes()) |bytes|
                    if (bytes == 0) "None" else self.size(bytes, RamBankSize)
                else
                    self.print("Unknown (${X:0>2})", .{header.ram_size}));
                row(ctx, "Game Boy Color", switch (ColorSupport.of(header.cgb_flag)) {
                    .none => "No",
                    .enhanced => "Enhanced",
                    .only => "Only",
                });
                row(ctx, "Super Game Boy", if (header.supportsSgb()) "Enhanced" else "No");
                row(ctx, "Licensee", self.licensee(Licensee.of(header)));
            });
        });
    }

    /// e.g. "2 MiB, 128 banks"
    fn size(self: *CartDetails, bytes: usize, bank_size: usize) []const u8 {
        const banks = bytes / bank_size;
        const plural = if (banks == 1) "" else "s";
        return if (bytes >= 1024 * 1024)
            self.print("{} MiB, {} bank{s}", .{ bytes / (1024 * 1024), banks, plural })
        else
            self.print("{} KiB, {} bank{s}", .{ bytes / 1024, banks, plural });
    }

    /// e.g. "Nintendo ($01)", with the code it's under
    fn licensee(self: *CartDetails, code: Licensee) []const u8 {
        const publisher = licensees.name(code) orelse "Unknown";
        return switch (code) {
            .new => |new| self.print("{s} ({s})", .{ publisher, new }),
            .old => |old| self.print("{s} (${X:0>2})", .{ publisher, old }),
        };
    }

    fn print(self: *CartDetails, comptime format: []const u8, args: anytype) []const u8 {
        const text = std.fmt.bufPrint(self.text[self.used..], format, args) catch return "…";
        self.used += text.len;
        return text;
    }
};

/// What the header says, with its name on the left
fn row(ctx: Context, name: []const u8, value: []const u8) void {
    cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow }, .child_gap = 24 } })({
        cl.text(name, ctx.text(.body, ctx.theme.text));
        cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow } } })({});
        cl.text(value, ctx.text(.body, ctx.theme.text));
    });
}
