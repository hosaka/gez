const cl = @import("zclay");

const colors = @import("colors.zig");

// re-usable components are just normal functions
fn sidebarItemComponent(index: u32, text: []const u8) void {
    cl.UI()(.{
        .id = .IDI("SidebarItem", index),
        .layout = .{ .sizing = .{ .w = .grow, .h = .fixed(50) } },
        .background_color = colors.ORANGE,
    })({
        cl.text(text, .{ .font_size = 24, .color = colors.BLUE });
    });
}

// the root of our layout tree
pub fn createLayout(ppu: *anyopaque) []cl.RenderCommand {
    cl.beginLayout();
    cl.UI()(.{
        .id = .ID("RootContainer"),
        .layout = .{ .direction = .left_to_right, .sizing = .grow, .padding = .all(16), .child_gap = 16 },
        .background_color = colors.WHITE,
    })({
        cl.UI()(.{
            .id = .ID("SidebarContainer"),
            .layout = .{
                .direction = .top_to_bottom,
                .sizing = .{ .w = .fixed(200), .h = .grow },
                .padding = .all(16),
                .child_gap = 16,
            },
            .background_color = colors.GRAY,
        })({
            // cl.UI()(.{})({});
            sidebarItemComponent(1, "Run");
            sidebarItemComponent(2, "Load");
            sidebarItemComponent(3, "Quit");
        });

        cl.UI()(.{
            .id = .ID("MainContainer"),
            .layout = .{ .sizing = .grow, .child_alignment = .center },
            .background_color = colors.GRAY,
        })({
            cl.UI()(.{
                .id = .ID("GameboyViewport"),
                .layout = .{ .sizing = .{ .w = .fixed(160), .h = .fixed(144) } },
                .background_color = colors.WHITE,
                .custom = .{ .custom_data = ppu },
                .user_data = null,
            })({
                //
            });
        });
    });
    return cl.endLayout();
}
