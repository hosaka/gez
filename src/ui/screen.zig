//! The Game Boy's screen in a bezel like the DMG's: small corners and one big one at the bottom
//! right, with the power LED to the left of the screen.

const cl = @import("zclay");

const Context = @import("context.zig").Context;
const button = @import("button.zig").button;
const theme = @import("theme.zig");

pub const Screen = struct {
    /// what the renderer draws the picture from, the PPU
    picture: *anyopaque,
    width: u16,
    height: u16,
    scale: u8,
    has_cart: bool,
    powered: bool,
    /// a file's being dragged over the window
    dropping: bool,
};

const padding_top = 20;
const padding_bottom = 28;
/// the left one has the LED in it
const padding_side = 28;
const led_size = 8;

/// Returns true when the empty screen's Load ROM is clicked
pub fn screen(ctx: Context, s: Screen) bool {
    const width: f32 = @floatFromInt(@as(u32, s.width) * s.scale);
    const height: f32 = @floatFromInt(@as(u32, s.height) * s.scale);
    // the LED sits about a third of the way down the screen, like on the DMG
    const led_top: u16 = @intFromFloat(@round(height * 0.3 - led_size / 2));

    var load_rom = false;
    cl.UI()(.{
        .id = .ID("Bezel"),
        .layout = .{ .padding = .{ .top = padding_top, .bottom = padding_bottom, .right = padding_side } },
        .background_color = ctx.theme.surface,
        .corner_radius = .{ .top_left = 8, .top_right = 8, .bottom_left = 8, .bottom_right = 40 },
        .border = .{ .color = ctx.theme.edge, .width = .outside(1) },
    })({
        cl.UI()(.{
            .layout = .{
                .sizing = .{ .w = .fixed(padding_side), .h = .grow },
                .padding = .{ .top = led_top },
                .child_alignment = .{ .x = .center },
            },
        })({
            cl.UI()(.{
                .id = .ID("PowerLed"),
                .layout = .{ .sizing = .{ .w = .fixed(led_size), .h = .fixed(led_size) } },
                .background_color = if (s.powered) theme.led_on else ctx.theme.edge,
                .corner_radius = .all(led_size / 2),
            })({});
        });

        if (s.has_cart) {
            cl.UI()(.{
                .id = .ID("Screen"),
                .layout = .{ .sizing = .{ .w = .fixed(width), .h = .fixed(height) } },
                // shows until the PPU draws its first frame
                .background_color = ctx.lcd[0],
                .custom = .{ .custom_data = s.picture },
            })({
                if (s.dropping) dropOverlay(ctx);
            });
        } else if (s.dropping) {
            cl.UI()(.{
                .id = .ID("Screen"),
                .layout = .{ .sizing = .{ .w = .fixed(width), .h = .fixed(height) } },
                .background_color = ctx.lcd[0],
            })({
                dropOverlay(ctx);
            });
        } else {
            // the empty slot, said on the screen in its own shades
            cl.UI()(.{
                .id = .ID("Screen"),
                .layout = .{
                    .direction = .top_to_bottom,
                    .sizing = .{ .w = .fixed(width), .h = .fixed(height) },
                    .child_alignment = .center,
                    .child_gap = 12,
                },
                .background_color = ctx.lcd[0],
            })({
                cl.text("No ROM loaded", theme.Text.body.config(ctx.lcd[2]));
                load_rom = button(ctx, .ID("ScreenLoadRom"), "Load ROM", .{ .looks = theme.lcdButton(ctx.lcd), .size = .small });
            });
        }
    });
    return load_rom;
}

/// Over the screen while a file's dragged over the window: the game shows faintly through it,
/// with a place to drop the file marked out
fn dropOverlay(ctx: Context) void {
    var veil = ctx.lcd[0];
    veil[3] = 220;
    cl.UI()(.{
        .layout = .{ .sizing = .grow, .padding = .all(8) },
        .background_color = veil,
    })({
        cl.UI()(.{
            .layout = .{ .sizing = .grow, .child_alignment = .center },
            .corner_radius = .all(6),
            .border = .{ .color = ctx.lcd[2], .width = .outside(2) },
        })({
            cl.text("Drop to play", theme.Text.body.config(ctx.lcd[3]));
        });
    });
}
