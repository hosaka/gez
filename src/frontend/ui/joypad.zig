//! The Game Boy's buttons on a touch screen, laid out like the DMG's: the d-pad on the left, B and
//! A on the right, Select and Start between them. They're under the screen in a window that's
//! taller than it's wide, otherwise either side of it.

const std = @import("std");
const cl = @import("zclay");

const Button = @import("gez").Button;
const Context = @import("context.zig").Context;
const clear = @import("theme.zig").clear;

pub const Place = enum { below, beside };

/// A d-pad arm's width, Android's smallest touch target
const arm = 48;
const dpad_size = 3 * arm;
const face_size = 64;
const small_width = 56;
const small_height = 20;
const gap = 24;
/// A finger that strays this far off a button is still on it
const slop = 12;

/// The room it's laid out in under the screen, at the least
pub const height_below = dpad_size + small_height + 32 + 3 * gap;
/// The same, for each side beside it
pub const width_beside = dpad_size + 2 * gap;

pub fn place(window: cl.Dimensions) Place {
    return if (window.h > window.w) .below else .beside;
}

pub fn below(ctx: Context, held: std.EnumSet(Button)) void {
    cl.UI()(.{
        .layout = .{
            .sizing = .grow,
            .direction = .top_to_bottom,
            .padding = .all(gap),
            .child_gap = gap,
            .child_alignment = .center,
        },
    })({
        cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow }, .child_alignment = .{ .y = .center } } })({
            dpad(ctx, held);
            cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow } } })({});
            faceButtons(ctx, held);
        });
        cl.UI()(.{ .layout = .{ .child_gap = gap } })({
            small(ctx, .select, held);
            small(ctx, .start, held);
        });
    });
}

/// The d-pad and Select on the left, B, A and Start on the right
pub fn beside(ctx: Context, side: enum { left, right }, held: std.EnumSet(Button)) void {
    cl.UI()(.{
        .layout = .{
            .sizing = .{ .w = .fixed(width_beside), .h = .grow },
            .direction = .top_to_bottom,
            .child_gap = gap,
            .child_alignment = .center,
        },
    })({
        switch (side) {
            .left => {
                dpad(ctx, held);
                small(ctx, .select, held);
            },
            .right => {
                faceButtons(ctx, held);
                small(ctx, .start, held);
            },
        }
    });
}

fn dpadId() cl.ElementId {
    return .ID("JoypadDpad");
}

fn dpad(ctx: Context, held: std.EnumSet(Button)) void {
    const rows = [3][3]?Button{
        .{ null, .up, null },
        .{ .left, null, .right },
        .{ null, .down, null },
    };
    cl.UI()(.{ .id = dpadId(), .layout = .{ .direction = .top_to_bottom } })({
        for (rows, 0..) |row, y| cl.UI()(.{})({
            for (row, 0..) |direction, x| {
                const middle = x == 1 and y == 1;
                const filled = direction != null or middle;
                const end = 8;
                cl.UI()(.{
                    .layout = .{ .sizing = .{ .w = .fixed(arm), .h = .fixed(arm) } },
                    .background_color = if (!filled) clear else if (direction != null and held.contains(direction.?)) ctx.theme.edge else ctx.theme.surface,
                    .corner_radius = if (direction) |which| switch (which) {
                        .up => .{ .top_left = end, .top_right = end },
                        .down => .{ .bottom_left = end, .bottom_right = end },
                        .left => .{ .top_left = end, .bottom_left = end },
                        .right => .{ .top_right = end, .bottom_right = end },
                        else => unreachable,
                    } else .{},
                })({});
            }
        });
    });
}

/// B lower down than A, like the DMG's tilt
fn faceButtons(ctx: Context, held: std.EnumSet(Button)) void {
    cl.UI()(.{ .layout = .{ .child_gap = 12 } })({
        cl.UI()(.{ .layout = .{ .padding = .{ .top = face_size / 2 } } })({
            face(ctx, .b, held);
        });
        cl.UI()(.{ .layout = .{ .padding = .{ .bottom = face_size / 2 } } })({
            face(ctx, .a, held);
        });
    });
}

fn face(ctx: Context, which: Button, held: std.EnumSet(Button)) void {
    cl.UI()(.{
        .id = buttonId(which),
        .layout = .{ .sizing = .{ .w = .fixed(face_size), .h = .fixed(face_size) }, .child_alignment = .center },
        .background_color = if (held.contains(which)) ctx.theme.edge else ctx.theme.surface,
        .corner_radius = .all(face_size / 2),
    })({
        cl.text(if (which == .a) "A" else "B", ctx.text(.title, ctx.theme.text));
    });
}

/// Select or Start, named below it like the DMG's
fn small(ctx: Context, which: Button, held: std.EnumSet(Button)) void {
    cl.UI()(.{
        .id = buttonId(which),
        .layout = .{ .direction = .top_to_bottom, .child_gap = 6, .child_alignment = .{ .x = .center } },
    })({
        cl.UI()(.{
            .layout = .{ .sizing = .{ .w = .fixed(small_width), .h = .fixed(small_height) } },
            .background_color = if (held.contains(which)) ctx.theme.edge else ctx.theme.surface,
            .corner_radius = .all(small_height / 2),
        })({});
        cl.text(if (which == .select) "SELECT" else "START", ctx.text(.small, ctx.theme.text));
    });
}

fn buttonId(which: Button) cl.ElementId {
    return switch (which) {
        .a => .ID("JoypadA"),
        .b => .ID("JoypadB"),
        .select => .ID("JoypadSelect"),
        .start => .ID("JoypadStart"),
        else => unreachable,
    };
}

/// The buttons the fingers are on, where they were laid out in the last frame
pub fn touched(fingers: []const [2]f32) std.EnumSet(Button) {
    var buttons: std.EnumSet(Button) = .empty;
    for (fingers) |finger| {
        for ([_]Button{ .a, .b, .select, .start }) |which| {
            if (within(buttonId(which), finger)) buttons.insert(which);
        }
        buttons.setUnion(directions(finger));
    }
    return buttons;
}

fn within(id: cl.ElementId, finger: [2]f32) bool {
    const element = cl.getElementData(id);
    if (!element.found) return false;
    const box = element.bounding_box;
    return finger[0] >= box.x - slop and finger[0] <= box.x + box.width + slop and
        finger[1] >= box.y - slop and finger[1] <= box.y + box.height + slop;
}

/// Toward the finger from the d-pad's middle. A thumb between two arms presses both, and one in
/// the middle neither, like the DMG's.
fn directions(finger: [2]f32) std.EnumSet(Button) {
    if (!within(dpadId(), finger)) return .empty;
    const box = cl.getElementData(dpadId()).bounding_box;
    const x = finger[0] - (box.x + box.width / 2);
    const y = finger[1] - (box.y + box.height / 2);
    if (@abs(x) < arm / 2 and @abs(y) < arm / 2) return .empty;
    const angle = std.math.radiansToDegrees(std.math.atan2(y, x));
    var pressed: std.EnumSet(Button) = .empty;
    if (@abs(angle) < 60) pressed.insert(.right);
    if (@abs(angle) > 120) pressed.insert(.left);
    if (angle > 30 and angle < 150) pressed.insert(.down);
    if (angle < -30 and angle > -150) pressed.insert(.up);
    return pressed;
}
