const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const bootrom = b.option(
        std.Build.LazyPath,
        "bootrom",
        "The DMG bootrom to build into gez, a 256 byte file.",
    ) orelse b.path("src/core/bootroms/SameBoy.bin");

    // the emulator on its own, which is all a package that depends on gez gets
    const gez = b.addModule("gez", .{
        .root_source_file = b.path("src/core/gez.zig"),
        .target = target,
        .optimize = optimize,
    });
    gez.addAnonymousImport("bootrom", .{ .root_source_file = bootrom });
    if (!b.isRoot()) return;

    const web = target.result.os.tag == .emscripten;
    const android = target.result.abi.isAndroid();
    const ios = target.result.os.tag == .ios;
    const test_step = b.step("test", "Run unit tests");
    // what's built for them doesn't run here
    if (!web and !android and !ios) {
        // a module's built at the optimize mode of the program it's in, so the apps can't have it
        const core_optimize = b.option(
            std.builtin.OptimizeMode,
            "core-optimize",
            "How the core's tests and the headless runner are built, as -Doptimize but safe for a debug build so the test ROMs run in a quarter of the time",
        ) orelse if (optimize == .debug) .safe else optimize;
        const core = b.createModule(.{ .root_source_file = b.path("src/core/gez.zig"), .target = target, .optimize = core_optimize });
        core.addAnonymousImport("bootrom", .{ .root_source_file = bootrom });
        test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = core })).step);
        const touches = b.createModule(.{ .root_source_file = b.path("src/mobile/touches.zig"), .target = target, .optimize = optimize });
        test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = touches })).step);
        addHeadless(b, target, core_optimize, core, test_step);
    }

    const ndk: ?Ndk = if (android) ndk: {
        const root = b.option([]const u8, "android-ndk", "The Android NDK to build for Android with, ANDROID_NDK_HOME by default") orelse
            b.graph.environ_map.get("ANDROID_NDK_HOME") orelse {
            b.getInstallStep().dependOn(&b.addFail("building for Android needs the NDK, from -Dandroid-ndk or ANDROID_NDK_HOME").step);
            return;
        };
        break :ndk .init(b, root, target.result);
    } else null;

    // On Linux the window is a Wayland one by default, an X11 one, or both built in with GLFW
    // picking one when it opens. Only what's built in needs its libraries.
    const linux_display = b.option(
        LinuxDisplay,
        "linux-display",
        "The window system on Linux: wayland (default), x11, or both (Wayland where the session has it)",
    ) orelse .wayland;

    // without raylib's audio module, which is another copy of the miniaudio that zaudio brings
    const raylib_dep = if (ndk) |android_ndk| b.lazyDependency("raylib-zig", .{
        .target = target,
        .optimize = optimize,
        .raudio = false,
        .platform = .android,
        .android_ndk = android_ndk.root,
        .android_api_version = b.fmt("{d}", .{android_ndk.api_level}),
    }) else if (ios)
        // for its sources and bindings, raylib's build has nothing for iOS
        b.lazyDependency("raylib-zig", .{ .raudio = false })
    else
        b.lazyDependency("raylib-zig", .{
            .target = target,
            .optimize = optimize,
            .raudio = false,
            .linux_display_backend = linux_display.raylibBackend(),
        });
    const zclay_dep = b.lazyDependency("zclay", .{ .target = target, .optimize = optimize });
    const zaudio_dep = b.lazyDependency("zaudio", .{ .target = target, .optimize = optimize });
    const nanosvg_dep = b.lazyDependency("nanosvg", .{});
    if (raylib_dep == null or zclay_dep == null or zaudio_dep == null or nanosvg_dep == null) return;

    const raylib = if (ndk) |android_ndk|
        androidRaylib(b, target, optimize, android_ndk, raylib_dep.?)
    else if (ios)
        iosRaylib(b, target, optimize, raylib_dep.?)
    else
        raylib_dep.?.module("raylib");
    // zclay's raylib renderer needs to share our raylib module's types and C library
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
            .{ .name = "demos", .module = b.createModule(.{ .root_source_file = b.path("roms/demos.zig") }) },
        },
    });
    frontend.linkLibrary(if (web or android or ios) ownMiniaudio(b, target, optimize, zaudio_dep.?) else zaudio_dep.?.artifact("miniaudio"));
    frontend.addIncludePath(nanosvg_dep.?.path("src"));
    frontend.addCSourceFile(.{ .file = b.path("src/frontend/render/nanosvg.c") });
    if (web) return addWeb(b, target, optimize, gez, frontend, raylib_dep.?.artifact("raylib"));
    if (ndk) |android_ndk| return addAndroid(b, target, optimize, android_ndk, frontend);
    if (ios) return addIos(b, target, optimize, frontend);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = frontend })).step);

    const clap_dep = b.lazyDependency("clap", .{}) orelse return;

    switch (target.result.os.tag) {
        .linux => withAppId(b, raylib_dep.?.artifact("raylib")),
        .macos => withFrameworks(frontend, raylib_dep.?.artifact("raylib")),
        else => {},
    }
    const desktop_options = b.addOptions();
    desktop_options.addOption([]const u8, "version", @import("build.zig.zon").version);
    const desktop = b.createModule(.{
        .root_source_file = b.path("src/desktop/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "frontend", .module = frontend },
            .{ .name = "gez", .module = gez },
            .{ .name = "clap", .module = clap_dep.module("clap") },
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

/// raylib's core is swapped for src/desktop/raylib_core.c, which includes it
fn withAppId(b: *std.Build, raylib: *std.Build.Step.Compile) void {
    for (raylib.root_module.link_objects.items) |object| {
        if (object != .c_source_files) continue;
        const sources = object.c_source_files;
        const core = for (sources.files, 0..) |file, i| {
            if (std.mem.eql(u8, file, "src/rcore.c")) break i;
        } else continue;
        sources.files = std.mem.concat(b.allocator, []const u8, &.{ sources.files[0..core], sources.files[core + 1 ..] }) catch @panic("OOM");
        raylib.root_module.addCSourceFile(.{ .file = b.path("src/desktop/raylib_core.c"), .flags = sources.flags });
        return;
    }
    @panic("raylib's build has no src/rcore.c to swap");
}

/// raylib's built against the macOS SDK its build fetches, so it builds off a Mac too, and what
/// links it has to find the frameworks there as well
fn withFrameworks(module: *std.Build.Module, raylib: *std.Build.Step.Compile) void {
    for (raylib.root_module.include_dirs.items) |dir| switch (dir) {
        .framework_path_system => |path| module.addSystemFrameworkPath(path),
        else => {},
    };
    // libobjc, which Foundation's re-exports
    for (raylib.root_module.lib_paths.items) |path| module.addLibraryPath(path);
}

/// emcc links the web app with the C libraries it uses into a page, installed in zig-out/web
fn addWeb(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, gez: *std.Build.Module, frontend: *std.Build.Module, raylib: *std.Build.Step.Compile) void {
    const emsdk = b.lazyDependency("emsdk", .{}) orelse return;
    const web = b.createModule(.{
        .root_source_file = b.path("src/web/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "frontend", .module = frontend },
            .{ .name = "gez", .module = gez },
        },
    });
    const app = b.addLibrary(.{ .name = "gez", .root_module = web });

    // raylib's build updates emsdk from GitHub every time, this only installs emscripten once
    for (raylib.step.dependencies.items, 0..) |dependency, i| if (std.mem.eql(u8, dependency.name, "Activate EMSDK")) {
        _ = raylib.step.dependencies.orderedRemove(i);
        break;
    };
    if (emsdk.builder.root.access(b.graph.io, ".emscripten", .{})) {} else |_| {
        const emsdk_script = emsdk.path("emsdk.py");
        var previous: ?*std.Build.Step = null;
        for ([_][]const []const u8{ &.{"update"}, &.{ "install", emscripten_version }, &.{ "activate", emscripten_version } }) |args| {
            const run = b.addSystemCommand(&.{"python3"});
            run.addFileArg(emsdk_script);
            run.addArgs(args);
            if (previous) |step| run.step.dependOn(step);
            previous = &run.step;
        }
        raylib.step.dependOn(previous.?);
    }

    const emcc = b.addSystemCommand(&.{"python3"});
    emcc.addFileArg(emsdk.path("upstream/emscripten/emcc.py"));
    // the C libraries are built with zig's undefined behaviour checks, which emcc has a runtime for
    emcc.addArgs(switch (optimize) {
        .debug => &.{ "-O0", "-g", "-sASSERTIONS=1", "-fsanitize=undefined" },
        .safe => &.{ "-O3", "-sASSERTIONS=1", "-fsanitize=undefined", "-fsanitize-minimal-runtime" },
        .fast => &.{"-O3"},
        .small => &.{"-Oz"},
    });
    emcc.addArgs(&.{
        "-sUSE_GLFW=3",
        "-sALLOW_MEMORY_GROWTH=1",
        // emscripten's 64 KiB isn't enough for clay's layout
        "-sSTACK_SIZE=4MB",
        "-sFORCE_FILESYSTEM=1",
        "-sGL_PREINITIALIZED_CONTEXT=1",
        "-lidbfs.js",
        "-sENVIRONMENT=web",
    });
    emcc.addArg("--js-library");
    emcc.addFileArg(b.path("src/web/gez.js"));
    emcc.addArg("--shell-file");
    emcc.addFileArg(b.path("src/web/shell.html"));

    // The C libraries are compiled against emscripten's libc, once it's installed, and emcc links
    // them with gez. raylib has the include path already, and clang won't have it as a system one
    // as well, which the others need to keep its headers' warnings to themselves.
    const sysroot_include = emsdk.path("upstream/emscripten/cache/sysroot/include");
    const graph = moduleGraph(b, web);
    for (graph.modules) |module| if (module != raylib.root_module) module.addSystemIncludePath(sysroot_include);
    for (graph.libraries) |library| {
        emcc.addArtifactArg(library);
        if (library != raylib) library.step.dependOn(&raylib.step);
    }
    app.step.dependOn(&raylib.step);
    emcc.addArtifactArg(app);

    emcc.addArg("-o");
    const page = emcc.addOutputFileArg("index.html");
    b.getInstallStep().dependOn(&b.addInstallDirectory(.{
        .source_dir = page.dirname(),
        .install_dir = .{ .custom = "web" },
        .install_subdir = "",
    }).step);

    b.installFile("assets/gez-favicon.svg", "web/gez-favicon.svg");

    const serve = b.addSystemCommand(&.{"python3"});
    serve.addFileArg(emsdk.path("upstream/emscripten/emrun.py"));
    serve.addArgs(&.{ "--no_browser", "--port", "8080" });
    serve.addFileArg(b.graph.path(.install_prefix, "web/index.html"));
    serve.step.dependOn(b.getInstallStep());
    b.step("run", "Serve gez on http://localhost:8080").dependOn(&serve.step);
}

/// The library GezActivity runs gez from, installed in zig-out/lib for the app in
/// src/mobile/android to package
fn addAndroid(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, ndk: Ndk, frontend: *std.Build.Module) void {
    const mobile = b.createModule(.{
        .root_source_file = b.path("src/mobile/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "frontend", .module = frontend }},
        .link_libc = true,
    });
    mobile.addLibraryPath(.{ .cwd_relative = ndk.lib_dir });
    for ([_][]const u8{ "android", "log", "EGL", "m", "dl" }) |name| mobile.linkSystemLibrary(name, .{});

    // devices with 16 KB pages only load a library that's aligned to them, and zig's own linker,
    // which it links x86_64 debug builds with, leaves the page size at 4 KB
    const lib = b.addLibrary(.{ .name = "gez", .linkage = .dynamic, .root_module = mobile, .use_llvm = true, .use_lld = true });
    lib.link_z_max_page_size = 16 * 1024;
    lib.setLibCFile(ndk.libc_file);
    for (moduleGraph(b, mobile).libraries) |library| library.setLibCFile(ndk.libc_file);
    makePositionIndependent(b, mobile);
    b.installArtifact(lib);
}

/// libgez.a, with the C libraries it uses merged into it, installed in zig-out/lib for the app in
/// src/mobile/ios to link
fn addIos(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, frontend: *std.Build.Module) void {
    const mobile = b.createModule(.{
        .root_source_file = b.path("src/mobile/ios.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "frontend", .module = frontend }},
        .link_libc = true,
    });
    const lib = b.addLibrary(.{ .name = "gez", .root_module = mobile });
    // what zig links into its own programs, which Xcode's linker hasn't got
    lib.bundle_compiler_rt = true;
    lib.bundle_ubsan_rt = true;

    // zig only finds the SDK for the Mac it's on by itself
    const sdk = std.zig.system.darwin.getSdk(b.allocator, b.graph.io, &target.result) orelse {
        b.getInstallStep().dependOn(&b.addFail("building for iOS needs Xcode's iOS SDK, which xcrun finds").step);
        return;
    };
    const libc_file = b.addWriteFiles().add("libc.txt", b.fmt(
        \\include_dir={0s}/usr/include
        \\sys_include_dir={0s}/usr/include
        \\crt_dir={0s}/usr/lib
        \\msvc_lib_dir=
        \\kernel32_lib_dir=
        \\cc_dir=
        \\darwin_sdk_dir={0s}
        \\
    , .{sdk}));
    lib.setLibCFile(libc_file);
    for (moduleGraph(b, mobile).libraries) |library| library.setLibCFile(libc_file);
    const libtool = b.addSystemCommand(&.{ "libtool", "-static", "-o" });
    const merged = libtool.addOutputFileArg("libgez.a");
    libtool.addArtifactArg(lib);
    for (moduleGraph(b, mobile).libraries) |library| libtool.addArtifactArg(library);
    b.getInstallStep().dependOn(&b.addInstallLibFile(merged, "libgez.a").step);
}

/// raylib-zig's module links the raylib it builds, which always has one of raylib's platforms in it
fn androidRaylib(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, ndk: Ndk, raylib_zig: *std.Build.Dependency) *std.Build.Module {
    const source = raylib_zig.builder.dependency("raylib", .{
        .target = target,
        .optimize = optimize,
        .platform = .android,
        .android_ndk = ndk.root,
        .android_api_version = b.fmt("{d}", .{ndk.api_level}),
    }).path("src");
    const raylib = mobileRaylib(b, target, optimize, source);
    raylib.addCMacro("GRAPHICS_API_OPENGL_ES2", "");
    raylib.addCMacro("_GNU_SOURCE", "");
    raylib.addCSourceFile(.{ .file = b.path("src/mobile/android_keys.c"), .flags = raylib_flags });
    raylib.addLibraryPath(.{ .cwd_relative = ndk.lib_dir });
    raylib.linkSystemLibrary("EGL", .{});
    raylib.linkSystemLibrary("GLESv2", .{});
    return raylibBindings(b, target, optimize, raylib_zig, raylib);
}

/// OpenGL ES 3, which every device iOS 18 runs on has, and has all of in its headers
fn iosRaylib(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, raylib_zig: *std.Build.Dependency) *std.Build.Module {
    const raylib = mobileRaylib(b, target, optimize, raylib_zig.builder.dependency("raylib", .{}).path("src"));
    raylib.addCMacro("GRAPHICS_API_OPENGL_ES3", "");
    raylib.addCMacro("GLES_SILENCE_DEPRECATION", "");
    raylib.addIncludePath(b.path("src/mobile/ios/gles"));
    raylib.addCSourceFile(.{ .file = b.path("src/mobile/ios_keys.c"), .flags = raylib_flags });
    return raylibBindings(b, target, optimize, raylib_zig, raylib);
}

/// raylib's drawing, with gez's own platform in src/mobile/raylib_platform.c
fn mobileRaylib(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, source: std.Build.LazyPath) *std.Build.Module {
    const raylib = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true });
    raylib.addCMacro("SUPPORT_MODULE_RAUDIO", "0");
    raylib.addCMacro("SUPPORT_MODULE_RMODELS", "0");
    raylib.addIncludePath(source);
    raylib.addCSourceFiles(.{ .root = source, .files = &.{ "rshapes.c", "rtextures.c", "rtext.c" }, .flags = raylib_flags });
    raylib.addCSourceFile(.{ .file = b.path("src/mobile/raylib_platform.c"), .flags = raylib_flags });
    return raylib;
}

const raylib_flags: []const []const u8 = &.{"-std=c99"};

fn raylibBindings(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, raylib_zig: *std.Build.Dependency, raylib: *std.Build.Module) *std.Build.Module {
    const bindings = b.createModule(.{
        .root_source_file = raylib_zig.path("lib/raylib.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    bindings.linkLibrary(b.addLibrary(.{ .name = "raylib", .root_module = raylib }));
    return bindings;
}

/// What zig needs of the Android NDK to build for Android: the libc and system libraries for the
/// target's API level, e.g. 29 in -Dtarget=aarch64-linux-android.29
const Ndk = struct {
    root: []const u8,
    api_level: u32,
    lib_dir: []const u8,
    libc_file: std.Build.LazyPath,

    fn init(b: *std.Build, root: []const u8, target: std.Target) Ndk {
        const host = switch (b.graph.host.result.os.tag) {
            .linux => "linux-x86_64",
            .macos => "darwin-x86_64",
            .windows => "windows-x86_64",
            else => |os| std.debug.panic("the Android NDK isn't made for {t}", .{os}),
        };
        const triple = switch (target.cpu.arch) {
            .aarch64 => "aarch64-linux-android",
            .x86_64 => "x86_64-linux-android",
            .arm => "arm-linux-androideabi",
            .x86 => "i686-linux-android",
            .riscv64 => "riscv64-linux-android",
            else => |arch| std.debug.panic("Android doesn't run on {t}", .{arch}),
        };
        const api_level = target.os.version_range.linux.android;
        const sysroot = b.pathJoin(&.{ root, "toolchains/llvm/prebuilt", host, "sysroot" });
        const lib_dir = b.pathJoin(&.{ sysroot, "usr/lib", triple, b.fmt("{d}", .{api_level}) });
        // raylib's own is for aarch64 at API level 24 and leaves out what zig needs
        const libc_file = b.addWriteFiles().add("libc.txt", b.fmt(
            \\include_dir={0s}/usr/include
            \\sys_include_dir={0s}/usr/include/{1s}
            \\crt_dir={2s}
            \\cc_dir={2s}
            \\msvc_lib_dir=
            \\kernel32_lib_dir=
            \\darwin_sdk_dir=
            \\
        , .{ sysroot, triple, lib_dir }));
        return .{ .root = root, .api_level = api_level, .lib_dir = lib_dir, .libc_file = libc_file };
    }
};

/// The headless runner, and a test for every ROM in roms/test
fn addHeadless(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, gez: *std.Build.Module, test_step: *std.Build.Step) void {
    // When a screenshot test fails, our screen gets written here for comparison with the expected one
    const actual_dir = b.graph.path(.install_prefix, "test-roms");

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
    const testrom = b.createModule(.{
        .root_source_file = b.path("src/headless/testrom.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "gez", .module = gez },
            .{ .name = "build_options", .module = testrom_options.createModule() },
        },
    });

    const rom_tests = b.addTest(.{
        .name = "rom-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.addWriteFiles().add("rom_tests.zig", romTestsSource(b)),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "testrom", .module = testrom }},
        }),
        .filters = rom_filters,
    });
    b.step("test-roms", "Run the test ROMs in roms/test, pick some with e.g. -Drom=blargg/cpu_instrs").dependOn(&b.addRunArtifact(rom_tests).step);

    const clap_dep = b.lazyDependency("clap", .{}) orelse return;
    const headless_options = b.addOptions();
    headless_options.addOptionPathUntracked("actual_dir", actual_dir);
    const headless = b.createModule(.{
        .root_source_file = b.path("src/headless/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "gez", .module = gez },
            .{ .name = "clap", .module = clap_dep.module("clap") },
            .{ .name = "build_options", .module = headless_options.createModule() },
        },
    });
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = headless })).step);

    // a developer tool that isn't installed with gez, the tests make sure it builds as they don't
    // look inside main
    const exe = b.addExecutable(.{ .name = "gez-headless", .root_module = headless });
    test_step.dependOn(&exe.step);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.addPassthruArgs();
    b.step("headless", "Run a ROM without a window, e.g. zig build headless -- roms/test/blargg/halt_bug.gb").dependOn(&run_cmd.step);
}

/// The one raylib's build installs
const emscripten_version = "4.0.19";

/// zaudio builds miniaudio without its Web Audio backend, as C on iOS, where it's Objective-C to
/// set up the app's audio session, and links it with a libpthread that's part of libc on Android
fn ownMiniaudio(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, zaudio: *std.Build.Dependency) *std.Build.Step.Compile {
    const miniaudio = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true });
    miniaudio.addIncludePath(zaudio.path("libs/miniaudio"));
    // EM_ASM needs GNU C
    const flags: []const []const u8 = &.{ "-std=gnu99", "-fno-sanitize=undefined" };
    miniaudio.addCSourceFile(.{ .file = zaudio.path("src/zaudio.c"), .flags = flags });
    miniaudio.addCSourceFile(.{
        .file = zaudio.path("libs/miniaudio/miniaudio.c"),
        .flags = flags,
        .language = if (target.result.os.tag == .ios) .objective_c else null,
    });
    return b.addLibrary(.{ .name = "miniaudio", .root_module = miniaudio });
}

/// The dependencies' C libraries aren't position independent unless they're asked to be, and a
/// position independent executable or a shared library can't link them otherwise
fn makePositionIndependent(b: *std.Build, root: *std.Build.Module) void {
    for (moduleGraph(b, root).modules) |module| module.pic = true;
}

/// Every module in `root`'s compilation, and in the libraries it links, which `getGraph` leaves
/// out
fn moduleGraph(b: *std.Build, root: *std.Build.Module) struct {
    modules: []const *std.Build.Module,
    libraries: []const *std.Build.Step.Compile,
} {
    var modules: std.array_hash_map.Auto(*std.Build.Module, void) = .empty;
    var libraries: std.array_hash_map.Auto(*std.Build.Step.Compile, void) = .empty;
    modules.put(b.allocator, root, {}) catch @panic("OOM");
    var next: usize = 0;
    while (next < modules.count()) : (next += 1) {
        const module = modules.keys()[next];
        for (module.import_table.values()) |imported| modules.put(b.allocator, imported, {}) catch @panic("OOM");
        for (module.link_objects.items) |object| switch (object) {
            .other_step => |library| {
                libraries.put(b.allocator, library, {}) catch @panic("OOM");
                modules.put(b.allocator, library.root_module, {}) catch @panic("OOM");
            },
            else => {},
        };
    }
    return .{ .modules = modules.keys(), .libraries = libraries.keys() };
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

    const known_failures = knownFailures(b, dir);
    for (known_failures) |rom| if (!contains(roms.items, rom)) {
        std.debug.panic("roms/test/{s} lists {s}, which isn't in roms/test", .{ known_failures_file, rom });
    };

    for (roms.items) |rom| {
        const expect = if (contains(known_failures, rom)) "expectKnownFailure" else "expectPass";
        source.print(b.allocator, "test \"{f}\" {{\n    try testrom.{s}(\"{f}\");\n}}\n", .{
            std.zig.fmtString(rom), expect, std.zig.fmtString(rom),
        }) catch @panic("OOM");
    }
    return source.items;
}

/// In roms/test, the ROMs gez doesn't pass yet
const known_failures_file = "known-failures.zon";

fn knownFailures(b: *std.Build, roms_dir: std.Io.Dir) []const []const u8 {
    b.dependOnFileContents(b.path("roms/test/" ++ known_failures_file));
    const source = roms_dir.readFileAllocOptions(b.graph.io, known_failures_file, b.allocator, .unlimited, .of(u8), 0) catch |err| {
        std.debug.panic("can't read roms/test/{s}: {t}", .{ known_failures_file, err });
    };
    var diagnostics: std.zon.parse.Diagnostics = undefined;
    return std.zon.parse.fromSlice([]const []const u8, .{
        .gpa = b.allocator,
        .arena = b.allocator,
        .source = source,
        .diagnostics = &diagnostics,
    }) catch |err| switch (err) {
        error.OutOfMemory => @panic("OOM"),
        error.ParseZon => diagnostics.fatal("roms/test/" ++ known_failures_file),
    };
}

fn contains(haystack: []const []const u8, needle: []const u8) bool {
    for (haystack) |item| if (std.mem.eql(u8, item, needle)) return true;
    return false;
}
