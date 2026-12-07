//! The ROM picker: a panel over the middle of the window listing a directory's folders and ROMs.
//! Up and Down move, Enter (or a click) opens a folder or picks a ROM, Left goes up a folder, Esc
//! or a click outside closes it.
//!
//! The text it shows lives in its listing, which clay's render commands point into until the
//! frame's drawn. So the listing only changes in `update`, at the start of the next frame, and a
//! click while it's being declared waits there until then.

const std = @import("std");
const cl = @import("zclay");

const Context = @import("context.zig").Context;
const Keys = @import("keys.zig").Keys;
const Listing = @import("listing.zig");
const button = @import("button.zig").button;
const theme = @import("theme.zig");
const Text = theme.Text;

pub const Picker = @This();

pub const Outcome = union(enum) {
    none,
    close,
    /// the ROM's path, in the buffer `update` was given
    pick: []const u8,
    /// Add ROM was clicked, for the platform's file dialog
    file_dialog,
};

pub const Options = struct {
    /// it doesn't go up out of this directory
    top: ?[]const u8 = null,
    /// it has Add ROM, for a ROM from the platform's file dialog
    file_dialog: bool = false,
};

const Row = union(enum) {
    parent,
    entry: Listing.Entry,
};

const max_width = 480;
const max_height = 420;
/// between the panel and the window's edges
const margin = 24;
const padding = 16;
const row_height = 28;
const z_index = 200;

gpa: std.mem.Allocator,
io: std.Io,
options: Options,
listing: Listing,
/// the highlighted row, the rows being the parent directory (where there is one) and then the
/// listing's entries
selected: usize,
/// a click from the last frame, for `update`
pending: ?union(enum) { row: usize, close, file_dialog } = null,
scroll: enum { keep, top, to_selected } = .top,
/// where the pointer was, it only highlights the row it's over when it moves
last_pointer: [2]f32 = .{ -1, -1 },
/// the directory's path as it's shown, cut short at the start to fit
path_label: [std.fs.max_path_bytes + "…".len]u8 = undefined,

pub fn open(gpa: std.mem.Allocator, io: std.Io, path: []const u8, options: Options) error{OutOfMemory}!Picker {
    var picker: Picker = .{ .gpa = gpa, .io = io, .options = options, .listing = try .read(gpa, io, path), .selected = 0 };
    picker.selected = picker.firstEntry();
    return picker;
}

pub fn deinit(self: *Picker) void {
    self.listing.deinit();
}

/// The directory it's showing
pub fn directory(self: *const Picker) []const u8 {
    return self.listing.path;
}

/// Moves with the keys, and acts on them or on a click from the last frame
pub fn update(self: *Picker, keys: Keys, picked: []u8) Outcome {
    const count = self.rowCount();
    if (self.pending) |pending| {
        self.pending = null;
        switch (pending) {
            .close => return .close,
            .file_dialog => return .file_dialog,
            .row => |row| if (row < count) {
                self.selected = row;
                return self.activate(row, picked);
            },
        }
    }

    if (keys.escape) return .close;
    if (keys.up and self.selected > 0) {
        self.selected -= 1;
        self.scroll = .to_selected;
    }
    if (keys.down and self.selected + 1 < count) {
        self.selected += 1;
        self.scroll = .to_selected;
    }
    if (keys.left) self.goUp();
    if (keys.enter and count > 0) return self.activate(self.selected, picked);
    // Right goes into a folder, but doesn't pick a ROM
    if (keys.right and count > 0) switch (self.rowAt(self.selected)) {
        .entry => |entry| if (entry.kind == .directory) self.goInto(entry.name),
        .parent => {},
    };
    return .none;
}

fn activate(self: *Picker, row: usize, picked: []u8) Outcome {
    switch (self.rowAt(row)) {
        .parent => self.goUp(),
        .entry => |entry| switch (entry.kind) {
            .directory => self.goInto(entry.name),
            .rom => {
                var buffer: std.heap.FixedBufferAllocator = .init(picked);
                const path = std.fs.path.join(buffer.allocator(), &.{ self.listing.path, entry.name }) catch return .none;
                return .{ .pick = path };
            },
        },
    }
    return .none;
}

fn goInto(self: *Picker, name: []const u8) void {
    const path = std.fs.path.join(self.gpa, &.{ self.listing.path, name }) catch return;
    defer self.gpa.free(path);
    self.show(path, null);
}

/// Up a directory, with the one it came out of highlighted
fn goUp(self: *Picker) void {
    const up = self.parent() orelse return;
    self.show(up, std.fs.path.basename(self.listing.path));
}

/// Lists `path` in place of the listing, highlighting the row named `select`. Both can point into
/// the listing it replaces.
fn show(self: *Picker, path: []const u8, select: ?[]const u8) void {
    const listing = Listing.read(self.gpa, self.io, path) catch return;
    var entry_selected: ?usize = null;
    if (select) |name| for (listing.entries, 0..) |entry, i| {
        if (std.mem.eql(u8, entry.name, name)) entry_selected = i;
    };
    self.listing.deinit();
    self.listing = listing;
    self.selected = if (entry_selected) |i| i + @intFromBool(self.parent() != null) else self.firstEntry();
    self.scroll = if (select != null) .to_selected else .top;
}

/// The directory it'd go up to, null at the root or at its top
fn parent(self: *const Picker) ?[]const u8 {
    if (self.options.top) |top| if (std.mem.eql(u8, self.listing.path, top)) return null;
    return self.listing.parent();
}

fn rowCount(self: *const Picker) usize {
    return @intFromBool(self.parent() != null) + self.listing.entries.len;
}

fn rowAt(self: *const Picker, row: usize) Row {
    if (self.parent() == null) return .{ .entry = self.listing.entries[row] };
    if (row == 0) return .parent;
    return .{ .entry = self.listing.entries[row - 1] };
}

/// The first entry rather than the parent, so that Enter doesn't go up a directory
fn firstEntry(self: *const Picker) usize {
    return if (self.parent() != null and self.listing.entries.len > 0) 1 else 0;
}

fn panelId() cl.ElementId {
    return .ID("PickerPanel");
}

fn footerButtonsId() cl.ElementId {
    return .ID("PickerFooterButtons");
}

pub fn fileDialogButtonId() cl.ElementId {
    return .ID("PickerFileDialog");
}

fn listId() cl.ElementId {
    return .ID("PickerList");
}

fn rowId(row: usize) cl.ElementId {
    return .IDI("PickerRow", @intCast(row));
}

/// Declares the picker over the whole window, `area` being the window's size
pub fn panel(self: *Picker, ctx: Context) void {
    const pointer = ctx.pointer.state;
    const count = self.rowCount();

    // a click outside the panel closes it, like the settings
    if (pointer.pressed and !cl.pointerOver(panelId())) self.pending = .close;
    // the row under the pointer is highlighted when it moves, so it doesn't fight the keys
    if (pointer.x != self.last_pointer[0] or pointer.y != self.last_pointer[1]) {
        self.last_pointer = .{ pointer.x, pointer.y };
        for (0..count) |row| if (cl.pointerOver(rowId(row))) {
            self.selected = row;
        };
    }
    self.scrollList();

    const area = ctx.area();
    const width = @min(max_width, area.width - 2 * margin);
    const height = @min(max_height, area.height - 2 * margin);
    const colors = ctx.theme;
    cl.UI()(.{
        .id = .ID("PickerScrim"),
        .layout = .{ .sizing = .{ .w = .fixed(ctx.window.w), .h = .fixed(ctx.window.h) }, .padding = ctx.insets, .child_alignment = .center },
        .background_color = theme.scrim,
        .floating = .{ .attach_to = .to_root, .z_index = z_index },
    })({
        cl.UI()(.{
            .id = panelId(),
            .layout = .{
                .direction = .top_to_bottom,
                .sizing = .{ .w = .fixed(width), .h = .fixed(height) },
                .padding = .all(padding),
                .child_gap = 12,
            },
            .background_color = colors.background,
            .corner_radius = .all(12),
            .border = .{ .color = colors.edge, .width = .outside(1) },
        })({
            cl.text("Open ROM", ctx.text(.title, colors.text));

            cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow } }, .clip = .{ .horizontal = true } })({
                cl.text(self.fitPath(ctx, width - 2 * padding), ctx.text(.small, colors.text));
            });

            cl.UI()(.{
                .id = listId(),
                .layout = .{ .direction = .top_to_bottom, .sizing = .grow },
                // long names are cut at its edge, rows don't clip as clay scrolls the innermost
                // clip under the pointer
                .clip = .{ .vertical = true, .horizontal = true, .child_offset = cl.getScrollOffset() },
            })({
                for (0..count) |row| self.declareRow(ctx, row);
                if (self.listing.failure) |err| {
                    message(ctx, "Can't open this folder, ", whyNot(err));
                } else if (self.listing.entries.len == 0) {
                    message(ctx, "No ROMs or folders here", "");
                }
            });

            cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow }, .child_alignment = .{ .y = .center } } })({
                const hint = "Enter opens, Esc closes";
                if (fitsBesideButtons(ctx, hint, width - 2 * padding)) cl.text(hint, ctx.text(.small, colors.text));
                cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow } } })({});
                cl.UI()(.{ .id = footerButtonsId(), .layout = .{ .child_gap = 8 } })({
                    if (self.options.file_dialog) {
                        if (button(ctx, fileDialogButtonId(), "Add ROM", .{ .looks = colors.secondary })) self.pending = .file_dialog;
                    }
                    if (button(ctx, .ID("PickerClose"), "Close", .{ .looks = colors.secondary })) self.pending = .close;
                });
            });
        });
    });
}

/// Whether the text fits in the foot of a panel `width` wide, beside its buttons as wide as they
/// were in the last frame
fn fitsBesideButtons(ctx: Context, text: []const u8, width: f32) bool {
    const buttons = cl.getElementData(footerButtonsId());
    if (!buttons.found) return true;
    var config = ctx.text(.small, ctx.theme.text);
    return ctx.measure_text(text, &config, {}).w + 8 <= width - buttons.bounding_box.width;
}

fn declareRow(self: *Picker, ctx: Context, row: usize) void {
    const id = rowId(row);
    if (ctx.pointer.interact(id).clicked) self.pending = .{ .row = row };

    const look = if (row == self.selected) ctx.theme.ghost.hovered else ctx.theme.ghost.rest;
    const text = ctx.text(.body, look.text);
    cl.UI()(.{
        .id = id,
        .layout = .{
            .sizing = .{ .w = .grow, .h = .fixed(row_height) },
            .padding = .axes(0, 12),
            .child_alignment = .{ .y = .center },
        },
        .background_color = look.fill,
        .corner_radius = .all(6),
        .border = .{ .color = look.edge, .width = .outside(1) },
    })({
        switch (self.rowAt(row)) {
            .parent => cl.text("..", text),
            .entry => |entry| {
                cl.text(entry.name, text);
                if (entry.kind == .directory) cl.text("/", text);
            },
        }
    });
}

/// A line in the list that isn't a row, for an empty or unreadable folder
fn message(ctx: Context, text: []const u8, reason: []const u8) void {
    cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow, .h = .fixed(row_height) }, .padding = .axes(0, 12), .child_alignment = .{ .y = .center } } })({
        cl.text(text, ctx.text(.small, ctx.theme.text));
        cl.text(reason, ctx.text(.small, ctx.theme.text));
    });
}

fn whyNot(err: anyerror) []const u8 {
    return switch (err) {
        error.AccessDenied, error.PermissionDenied => "you don't have permission",
        error.FileNotFound => "it isn't there any more",
        error.NotDir => "it isn't a folder",
        else => @errorName(err),
    };
}

/// Scrolls the list to the top, or just far enough to show the highlighted row
fn scrollList(self: *Picker) void {
    defer self.scroll = .keep;
    const data = cl.getScrollContainerData(listId());
    if (!data.found) return;
    const position = data.scroll_position;
    switch (self.scroll) {
        .keep => {},
        .top => position.* = .{ .x = 0, .y = 0 },
        .to_selected => {
            const top: f32 = @floatFromInt(self.selected * row_height);
            const bottom = top + row_height;
            const view = data.scroll_container_dimensions.h;
            if (top + position.y < 0) {
                position.y = -top;
            } else if (bottom + position.y > view) {
                position.y = view - bottom;
            }
        },
    }
}

/// The path, with as many folders left off the start as it takes to fit in `width`
fn fitPath(self: *Picker, ctx: Context, width: f32) []const u8 {
    var config = ctx.text(.small, ctx.theme.text);
    const full = self.listing.path;
    if (ctx.measure_text(full, &config, {}).w <= width) return full;
    var label = full;
    for (full[1..], 1..) |char, i| {
        if (!std.fs.path.isSep(char)) continue;
        label = std.fmt.bufPrint(&self.path_label, "…{s}", .{full[i..]}) catch full;
        if (ctx.measure_text(label, &config, {}).w <= width) break;
    }
    return label;
}
