const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // gez's own debug build runs the Game Boy at about half speed, which is too slow to play, but a
    // package that depends on gez gets what it asks for
    const core_optimize = b.option(
        std.builtin.OptimizeMode,
        "core-optimize",
        "How the emulator's built, as -Doptimize but safe for gez's own debug build so it plays at full speed",
    ) orelse if (optimize == .debug and b.isRoot()) .safe else optimize;

    const bootrom = b.option(
        std.Build.LazyPath,
        "bootrom",
        "The DMG bootrom to build into gez, a 256 byte file.",
    ) orelse b.path("src/core/bootroms/SameBoy.bin");

    // the emulator on its own, which is all a package that depends on gez gets
    const gez = b.addModule("gez", .{
        .root_source_file = b.path("src/core/gez.zig"),
        .target = target,
        .optimize = core_optimize,
    });
    gez.addAnonymousImport("bootrom", .{ .root_source_file = bootrom });
    if (!b.isRoot()) return;

    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = gez })).step);
    addTestRoms(b, target, core_optimize, bootrom, test_step);

    // On Linux the window is a Wayland one by default, an X11 one, or both built in with GLFW
    // picking one when it opens. Only what's built in needs its libraries.
    const linux_display = b.option(
        LinuxDisplay,
        "linux-display",
        "The window system on Linux: wayland (default), x11, or both (Wayland where the session has it)",
    ) orelse .wayland;

    // without raylib's audio module, which is another copy of the miniaudio that zaudio brings
    const raylib_dep = b.lazyDependency("raylib-zig", .{
        .target = target,
        .optimize = optimize,
        .raudio = false,
        .linux_display_backend = linux_display.raylibBackend(),
    });
    const zclay_dep = b.lazyDependency("zclay", .{ .target = target, .optimize = optimize });
    const zaudio_dep = b.lazyDependency("zaudio", .{ .target = target, .optimize = optimize });
    const clap_dep = b.lazyDependency("clap", .{});
    const nanosvg_dep = b.lazyDependency("nanosvg", .{});
    if (raylib_dep == null or zclay_dep == null or zaudio_dep == null or clap_dep == null or nanosvg_dep == null) return;

    // zclay's raylib renderer needs to share our raylib module's types and C library
    const raylib = raylib_dep.?.module("raylib");
    const renderer_raylib = zclay_dep.?.module("renderer_raylib");
    renderer_raylib.addImport("raylib", raylib);

    const frontend = b.createModule(.{
        .root_source_file = b.path("src/frontend/frontend.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "gez", .module = gez },
            .{ .name = "raylib", .module = raylib },
            .{ .name = "zclay", .module = zclay_dep.?.module("zclay") },
            .{ .name = "renderer_raylib", .module = renderer_raylib },
            .{ .name = "zaudio", .module = zaudio_dep.?.module("root") },
        },
    });
    frontend.linkLibrary(raylib_dep.?.artifact("raylib"));
    frontend.linkLibrary(zaudio_dep.?.artifact("miniaudio"));
    frontend.addIncludePath(nanosvg_dep.?.path("src"));
    frontend.addCSourceFile(.{ .file = b.path("src/frontend/render/nanosvg.c") });
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = frontend })).step);

    const desktop_options = b.addOptions();
    desktop_options.addOption([]const u8, "version", @import("build.zig.zon").version);
    const desktop = b.createModule(.{
        .root_source_file = b.path("src/desktop/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "frontend", .module = frontend },
            .{ .name = "gez", .module = gez },
            .{ .name = "clap", .module = clap_dep.?.module("clap") },
            .{ .name = "build_options", .module = desktop_options.createModule() },
        },
    });
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = desktop })).step);

    const exe = b.addExecutable(.{ .name = "gez", .root_module = desktop });
    if (b.option(bool, "pie", "Build a position independent executable") orelse false) {
        exe.pie = true;
        makePositionIndependent(b, desktop);
    }
    // a console window would open next to it when it's started from the Start menu, but a debug
    // build keeps it for the logs
    if (target.result.os.tag == .windows and optimize != .debug) exe.subsystem = .windows;
    b.installArtifact(exe);

    // gez finds its resources next to itself, the way they're laid out installed:
    // <prefix>/bin/gez and <prefix>/share/gez/resources (zig-out for a local build)
    b.installDirectory(.{
        .source_dir = b.path("src/frontend/resources"),
        .install_dir = .{ .custom = "share/gez" },
        .install_subdir = "resources",
        .exclude_extensions = built_in_resources,
    });

    // for ZLS's build-on-save, which looks for a step named check
    const check = b.step("check", "Check if gez compiles");
    check.dependOn(&b.addExecutable(.{ .name = "gez", .root_module = desktop }).step);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    b.step("run", "Run the app").dependOn(&run_cmd.step);
}

/// The headless runner, and a test for every ROM in roms/test. They look inside the console, so
/// they're built from the core's files rather than from the gez module.
fn addTestRoms(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, bootrom: std.Build.LazyPath, test_step: *std.Build.Step) void {
    // When a screenshot test fails, our screen gets written here for comparison with the expected one
    const actual_dir = b.graph.path(.install_prefix, "test-roms");

    const headless_options = b.addOptions();
    headless_options.addOptionPathUntracked("actual_dir", actual_dir);
    const headless_mod = b.createModule(.{
        .root_source_file = b.path("src/core/headless.zig"),
        .target = target,
        .optimize = optimize,
    });
    headless_mod.addAnonymousImport("bootrom", .{ .root_source_file = bootrom });
    headless_mod.addOptions("build_options", headless_options);
    const headless_exe = b.addExecutable(.{ .name = "gez-headless", .root_module = headless_mod });
    b.installArtifact(headless_exe);

    // runs straight from the cache, so it doesn't need to build the app too
    const headless_cmd = b.addRunArtifact(headless_exe);
    headless_cmd.addPassthruArgs();
    b.step("headless", "Run a ROM without a window, e.g. zig build headless -- roms/test/blargg/halt_bug.gb").dependOn(&headless_cmd.step);

    // Pick some with -Drom, e.g. -Drom=mooneye-test-suite/acceptance/timer
    const rom_filters = b.option([]const []const u8, "rom", "Only run the test ROMs with this in their path") orelse &.{};
    const testrom_options = b.addOptions();
    // a directory option, so the tests re-run when a ROM changes and not just when the code does
    testrom_options.addOptionPathDirectory("roms_dir", b.path("roms/test"));
    testrom_options.addOptionPathUntracked("actual_dir", actual_dir);

    // The test ROMs check the DMG from where its own bootrom hands over. Skipping the bootrom
    // starts them there, the way the DMG's would leave them, so they don't need Nintendo's.
    const rom_skip_bootrom = b.option(
        bool,
        "skip-bootrom",
        "Start the test ROMs at 0x0100 as the DMG's bootrom would leave them, without running one (default: true)",
    ) orelse true;
    testrom_options.addOption(bool, "skip_bootrom", rom_skip_bootrom);
    const testrom_mod = b.createModule(.{
        .root_source_file = b.path("src/core/testrom.zig"),
        .target = target,
        .optimize = .safe,
    });
    testrom_mod.addOptions("build_options", testrom_options);
    testrom_mod.addAnonymousImport("bootrom", .{ .root_source_file = bootrom });
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = testrom_mod })).step);

    const rom_tests = b.addTest(.{
        .name = "rom-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.addWriteFiles().add("rom_tests.zig", romTestsSource(b)),
            .target = target,
            .optimize = .safe,
            .imports = &.{.{ .name = "testrom", .module = testrom_mod }},
        }),
        .filters = rom_filters,
    });
    b.step("test-roms", "Run the test ROMs in roms/test, pick some with e.g. -Drom=blargg/cpu_instrs").dependOn(&b.addRunArtifact(rom_tests).step);
}

/// The dependencies' C libraries aren't position independent unless they're asked to be, and a
/// position independent executable can't link them otherwise
fn makePositionIndependent(b: *std.Build, root: *std.Build.Module) void {
    var modules: std.array_hash_map.Auto(*std.Build.Module, void) = .empty;
    modules.put(b.allocator, root, {}) catch @panic("OOM");
    var next: usize = 0;
    while (next < modules.count()) : (next += 1) {
        const module = modules.keys()[next];
        module.pic = true;
        for (module.import_table.values()) |imported| modules.put(b.allocator, imported, {}) catch @panic("OOM");
        for (module.link_objects.items) |object| switch (object) {
            .other_step => |library| modules.put(b.allocator, library.root_module, {}) catch @panic("OOM"),
            else => {},
        };
    }
}

/// The window systems gez can be built for on Linux, with `-Dlinux-display`
const LinuxDisplay = enum {
    wayland,
    x11,
    both,

    /// raylib-zig's own names for them, as its build.zig can't be imported for its enum until it's
    /// been fetched
    fn raylibBackend(self: LinuxDisplay) []const u8 {
        return switch (self) {
            .wayland => "Wayland",
            .x11 => "X11",
            .both => "Both",
        };
    }
};

/// What's in the frontend's resources that's built into gez, which an install leaves out: the
/// built-in font, and every SVG with the icons' directory
const built_in_resources: []const []const u8 = &.{ "RobotoMono-Regular.ttf", ".svg", "icons" };

/// A zig file with a test for every .gb in roms/test.
fn romTestsSource(b: *std.Build) []const u8 {
    const io = b.graph.io;
    var source: std.ArrayList(u8) = .empty;
    source.appendSlice(b.allocator,
        \\// Generated by build.zig, a test for every ROM in roms/test
        \\const testrom = @import("testrom");
        \\
        \\
    ) catch @panic("OOM");

    var dir = b.root.openDir(io, "roms/test", .{ .iterate = true }) catch return source.items;
    defer dir.close(io);
    var walker = dir.walk(b.allocator) catch @panic("OOM");
    defer walker.deinit();

    // build.zig's output is cached, this makes zig run it again when ROMs are added or removed
    b.dependOnDirectoryContents(b.path("roms/test"));

    var roms: std.ArrayList([]const u8) = .empty;
    while (walker.next(io) catch |err| std.debug.panic("can't read roms/test: {t}", .{err})) |entry| {
        switch (entry.kind) {
            .directory => b.dependOnDirectoryContents(b.path(b.fmt("roms/test/{s}", .{entry.path}))),
            .file => if (std.mem.endsWith(u8, entry.path, ".gb")) {
                roms.append(b.allocator, b.dupe(entry.path)) catch @panic("OOM");
            },
            else => {},
        }
    }
    // the walk order is up to the file system
    std.mem.sort([]const u8, roms.items, {}, struct {
        fn lessThan(_: void, lhs: []const u8, rhs: []const u8) bool {
            return std.mem.lessThan(u8, lhs, rhs);
        }
    }.lessThan);

    for (roms.items) |rom| {
        source.print(b.allocator, "test \"{f}\" {{\n    try testrom.expectPass(\"{f}\");\n}}\n", .{
            std.zig.fmtString(rom), std.zig.fmtString(rom),
        }) catch @panic("OOM");
    }
    return source.items;
}
