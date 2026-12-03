const std = @import("std");

// Although this function looks imperative, it does not perform the build
// directly and instead it mutates the build graph (`b`) that will be then
// executed by an external runner. The functions in `std.Build` implement a DSL
// for defining build steps and express dependencies between them, allowing the
// build runner to parallelize the build automatically (and the cache system to
// know when a step doesn't need to be re-run).
pub fn build(b: *std.Build) void {
    // Standard target options allow the person running `zig build` to choose
    // what target to build for. Here we do not override the defaults, which
    // means any target is allowed, and the default is native. Other options
    // for restricting supported target set are available.
    const target = b.standardTargetOptions(.{});
    // Standard optimization options allow the person running `zig build` to select
    // between debug, safe, fast, and small. Here we do not
    // set a preferred release mode, allowing the user to decide how to optimize.
    const optimize = b.standardOptimizeOption(.{});
    // It's also possible to define more custom flags to toggle optional features
    // of this build script using `b.option()`. All defined flags (including
    // target and optimize options) will be listed when running `zig build --help`
    // in this directory.

    // This creates a module, which represents a collection of source files alongside
    // some compilation options, such as optimization mode and linked system libraries.
    // b.createModule defines a new module just like b.addModule but, unlike
    // b.addModule, it does not expose the module to consumers of this package,
    // which is why in this case we don't have to give it a name.
    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        // Target and optimization levels must be explicitly wired in when
        // defining an executable or library (in the root module), and you
        // can also hardcode a specific target for an executable or library
        // definition if desireable (e.g. firmware for embedded devices).
        .target = target,
        .optimize = optimize,
    });

    // On Linux the window is a Wayland one by default, an X11 one, or both built in with GLFW
    // picking one when it opens. Only what's built in needs its libraries.
    const linux_display = b.option(
        LinuxDisplay,
        "linux-display",
        "The window system on Linux: wayland (default), x11, or both (Wayland where the session has it)",
    ) orelse .wayland;

    // Zig Raylib, without its audio module: that's another copy of miniaudio, which zaudio brings
    const raylib_dep = b.dependency("raylib-zig", .{
        .target = target,
        .optimize = optimize,
        .raudio = false,
        .linux_display_backend = linux_display.raylibBackend(),
    });
    exe_mod.addImport("raylib", raylib_dep.module("raylib"));
    exe_mod.linkLibrary(raylib_dep.artifact("raylib")); // raylib C library

    // Zig Clay
    const zclay_dep = b.dependency("zclay", .{
        .target = target,
        .optimize = optimize,
    });
    exe_mod.addImport("zclay", zclay_dep.module("zclay"));

    // zclay's builtin raylib renderer, it needs our raylib module so that it
    // shares the same raylib types and C library.
    const renderer_raylib = zclay_dep.module("renderer_raylib");
    renderer_raylib.addImport("raylib", raylib_dep.module("raylib"));
    exe_mod.addImport("renderer_raylib", renderer_raylib);

    // zaudio, Zig bindings for miniaudio, which plays the sound
    const zaudio_dep = b.dependency("zaudio", .{
        .target = target,
        .optimize = optimize,
    });
    exe_mod.addImport("zaudio", zaudio_dep.module("root"));
    exe_mod.linkLibrary(zaudio_dep.artifact("miniaudio"));

    // zig-clap, for the command line
    exe_mod.addImport("clap", b.dependency("clap", .{}).module("clap"));

    // nanosvg, which draws the icons and art from their SVGs
    const nanosvg_dep = b.dependency("nanosvg", .{});
    exe_mod.addIncludePath(nanosvg_dep.path("src"));
    exe_mod.addCSourceFile(.{ .file = b.path("src/render/nanosvg.c") });

    // The bootrom gez runs unless it's given another, built into gez.
    const bootrom = b.option(
        std.Build.LazyPath,
        "bootrom",
        "The DMG bootrom to build into gez, a 256 byte file.",
    ) orelse b.path("src/bootroms/SameBoy.bin");
    exe_mod.addAnonymousImport("bootrom", .{ .root_source_file = bootrom });

    // gez's version, from build.zig.zon
    const exe_options = b.addOptions();
    exe_options.addOption([]const u8, "version", @import("build.zig.zon").version);
    exe_mod.addOptions("build_options", exe_options);

    // Here we define an executable. An executable needs to have a root module
    // which needs to expose a `main` function.
    const exe = b.addExecutable(.{
        .name = "gez",
        .root_module = exe_mod,
    });

    // This declares intent for the executable to be installed into the
    // install prefix when running `zig build` (i.e. when executing the default
    // step). By default the install prefix is `zig-out/` but can be overridden
    // by passing `--prefix` or `-p`.
    b.installArtifact(exe);

    // gez finds its resources next to itself, the way they're laid out installed:
    // <prefix>/bin/gez and <prefix>/share/gez/resources (zig-out for a local build). What's
    // built into the executable isn't installed.
    b.installDirectory(.{
        .source_dir = b.path("src/resources"),
        .install_dir = .{ .custom = "share/gez" },
        .install_subdir = "resources",
        .exclude_extensions = builtInResources(b),
    });

    // ZLS Build-On-Save. Re-defining the same executable but
    // we're binding it to a dedicated build step. There is no installArtifact.
    const exe_check = b.addExecutable(.{
        .name = "gez",
        .root_module = exe_mod,
    });

    // Add the "check" step which will be detected by ZLS and automatically
    // enable Build-On-Save.
    const check = b.step("check", "Check if gez compiles");
    check.dependOn(&exe_check.step);

    // This creates a top level step. Top level steps have a name and can be
    // invoked by name when running `zig build` (e.g. `zig build run`).
    // This will evaluate the `run` step rather than the default step.
    // For a top level step to actually do something, it must depend on other
    // steps (e.g. a Run step, as we will see in a moment).
    const run_step = b.step("run", "Run the app");

    // This creates a RunArtifact step in the build graph. A RunArtifact step
    // invokes an executable compiled by Zig. Steps will only be executed by the
    // runner if invoked directly by the user (in the case of top level steps)
    // or if another step depends on it, so it's up to you to define when and
    // how this Run step will be executed. In our case we want to run it when
    // the user runs `zig build run`, so we create a dependency link.
    const run_cmd = b.addRunArtifact(exe);
    run_step.dependOn(&run_cmd.step);

    // By making the run step depend on the default step, it will be run from the
    // installation directory rather than directly from within the cache directory.
    run_cmd.step.dependOn(b.getInstallStep());

    // This allows the user to pass arguments to the application in the build
    // command itself, like this: `zig build run -- arg1 arg2 etc`
    run_cmd.addPassthruArgs();

    // Headless runner, no window or raylib, runs a ROM and reports its test result.
    // Run with `zig build headless -- roms/test/blargg/halt_bug.gb`
    const headless_mod = b.createModule(.{
        .root_source_file = b.path("src/headless.zig"),
        .target = target,
        .optimize = optimize,
    });
    headless_mod.addAnonymousImport("bootrom", .{ .root_source_file = bootrom });
    const headless_exe = b.addExecutable(.{
        .name = "gez-headless",
        .root_module = headless_mod,
    });
    b.installArtifact(headless_exe);

    // runs straight from the cache, so it doesn't need to build the raylib exe too
    const headless_cmd = b.addRunArtifact(headless_exe);
    headless_cmd.addPassthruArgs();
    const headless_step = b.step("headless", "Run a ROM without a window, e.g. zig build headless -- roms/test/blargg/halt_bug.gb");
    headless_step.dependOn(&headless_cmd.step);

    // When a screenshot test fails, our screen gets written here for comparison with the expected one
    const actual_dir = b.graph.path(.install_prefix, "test-roms");
    const headless_options = b.addOptions();
    headless_options.addOptionPathUntracked("actual_dir", actual_dir);
    headless_mod.addOptions("build_options", headless_options);

    // Every ROM in roms/test is a zig test, run with `zig build test-roms`. Pick some with
    // -Drom, e.g. -Drom=mooneye-test-suite/acceptance/timer.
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
        .root_source_file = b.path("src/testrom.zig"),
        .target = target,
        .optimize = .ReleaseSafe,
    });
    testrom_mod.addOptions("build_options", testrom_options);
    testrom_mod.addAnonymousImport("bootrom", .{ .root_source_file = bootrom });

    const rom_tests = b.addTest(.{
        .name = "rom-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.addWriteFiles().add("rom_tests.zig", romTestsSource(b)),
            .target = target,
            .optimize = .ReleaseSafe,
            .imports = &.{.{ .name = "testrom", .module = testrom_mod }},
        }),
        .filters = rom_filters,
    });
    const rom_tests_step = b.step("test-roms", "Run the test ROMs in roms/test, pick some with e.g. -Drom=blargg/cpu_instrs");
    rom_tests_step.dependOn(&b.addRunArtifact(rom_tests).step);

    // Creates an executable that will run `test` blocks from the executable's
    // root module.
    const exe_unit_tests = b.addTest(.{
        .root_module = exe_mod,
    });

    // A run step that will run the test executable.
    const run_exe_unit_tests = b.addRunArtifact(exe_unit_tests);

    // A top level step for running all tests.
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_exe_unit_tests.step);

    // Just like flags, top level steps are also listed in the `--help` menu.
    //
    // The Zig build system is entirely implemented in userland, which means
    // that it cannot hook into private compiler APIs. All compilation work
    // orchestrated by the build system will result in other Zig compiler
    // subcommands being invoked with the right flags defined. You can observe
    // these invocations when one fails (or you pass a flag to increase
    // verbosity) to validate assumptions and diagnose problems.
    //
    // Lastly, the Zig build system is relatively simple and self-contained,
    // and reading its source code will allow you to master it.
}

/// The window systems gez can be built for on Linux, with `-Dlinux-display`
const LinuxDisplay = enum {
    wayland,
    x11,
    both,

    fn raylibBackend(self: LinuxDisplay) @import("raylib-zig").LinuxDisplayBackend {
        return switch (self) {
            .wayland => .Wayland,
            .x11 => .X11,
            .both => .Both,
        };
    }
};

/// What's in src/resources that's built into gez: the built-in font, and the icons
/// with their directory. An install leaves these out.
fn builtInResources(b: *std.Build) []const []const u8 {
    const io = b.graph.io;
    var paths: std.ArrayList([]const u8) = .empty;
    paths.appendSlice(b.allocator, &.{ "RobotoMono-Regular.ttf", "icons" }) catch @panic("OOM");

    var dir = b.root.openDir(io, "src/resources/icons", .{ .iterate = true }) catch |err|
        std.debug.panic("can't read src/resources/icons: {t}", .{err});
    defer dir.close(io);
    // build.zig's output is cached, this makes zig run it again when icons are added or removed
    b.dependOnDirectoryContents(b.path("src/resources/icons"));
    var entries = dir.iterate();
    while (entries.next(io) catch |err| std.debug.panic("can't read src/resources/icons: {t}", .{err})) |entry| {
        paths.append(b.allocator, b.fmt("icons/{s}", .{entry.name})) catch @panic("OOM");
    }
    return paths.items;
}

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
