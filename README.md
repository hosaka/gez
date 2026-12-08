<div align="center">
  <h1>gez</h1>
  <img src="assets/gezuana-icon.svg" alt="Gez Icon" width="140">
</div>

[![AI:W WRITE](https://img.shields.io/badge/AI-WRITE-grey?style=flat&logoSize=auto&labelColor=13171f)](https://0rwx.com)

A Game Boy emulator in Zig! Play original Game Boy games on Linux, macOS, Windows, on Mobile and in the browser. Supports save states, gamepads and has a cute mascot called Gezuana (aka Gezzy).

# Screenshots
<div align="center">

|           | Home | Running | Picker | Settings |
|-----------|------|---------|--------|----------|
| **Light** | [<img src="assets/screenshots/home-light.png" alt="Gezzy on the screen with no ROM in (light theme)" width="180">](assets/screenshots/home-light.png) | [<img src="assets/screenshots/running-light.png" alt="The Pocket demo running with the cart's details open (light theme)" width="180">](assets/screenshots/running-light.png) | [<img src="assets/screenshots/picker-light.png" alt="The ROM picker open over the Pocket demo (light theme)" width="180">](assets/screenshots/picker-light.png) | [<img src="assets/screenshots/settings-light.png" alt="Settings open over the Pocket demo (light theme)" width="180">](assets/screenshots/settings-light.png) |
| **Dark** | [<img src="assets/screenshots/home-dark.png" alt="Gezzy on the screen with no ROM in (dark theme)" width="180">](assets/screenshots/home-dark.png) | [<img src="assets/screenshots/running-dark.png" alt="The Pocket demo running with the cart's details open (dark theme)" width="180">](assets/screenshots/running-dark.png) | [<img src="assets/screenshots/picker-dark.png" alt="The ROM picker open over the Pocket demo (dark theme)" width="180">](assets/screenshots/picker-dark.png) | [<img src="assets/screenshots/settings-dark.png" alt="Settings open over the Pocket demo (dark theme)" width="180">](assets/screenshots/settings-dark.png) |
| **Custom** | [<img src="assets/screenshots/home-custom.png" alt="Gezzy on the screen with no ROM in (Noctalia theme)" width="180">](assets/screenshots/home-custom.png) | [<img src="assets/screenshots/running-custom.png" alt="The Pocket demo running with the cart's details open (Noctalia theme)" width="180">](assets/screenshots/running-custom.png) | [<img src="assets/screenshots/picker-custom.png" alt="The ROM picker open over the Pocket demo (Noctalia theme)" width="180">](assets/screenshots/picker-custom.png) | [<img src="assets/screenshots/settings-custom.png" alt="Settings open over the Pocket demo (Noctalia theme)" width="180">](assets/screenshots/settings-custom.png) |

</div>

# Build

## Dependencies

gez builds with [Zig](https://ziglang.org/download/) 0.17 but there are platform specific dependencies as well.

## Desktop

Run `zig build` to builds gez, and `zig build run` to run it.

### Linux

On Linux gez is built for Wayland by default. `-Dlinux-display=x11` builds it for X11 instead, and `-Dlinux-display=both` builds in both, with the window defaulting to Wayland when the session has it and on X11 otherwise. You need the following dependencies, as well as OpenGL.

#### Void Linux:
```sh
# Wayland
xbps-install -Su libglvnd-devel wayland-devel libxkbcommon-devel
# X11
xbps-install -Su libglvnd-devel libXrandr-devel libXinerama-devel libXi-devel libXcursor-devel
```

### MacOS

Needs nothing besides Zig, raylib's build fetches the macOS frameworks it links against. gez can be cross-compiled for Apple Silicon Macs from another platform as well, with `-Dtarget=aarch64-macos`.

Releases are not signed. The first time macOS refuses to open it, allow it with **Open Anyway** in "System Settings -> Privacy & Security".

### Windows

Needs nothing besides Zig. gez can be cross-compiled for Windows from another platform as well, with `-Dtarget=x86_64-windows`.

## Web

Build with `-Dtarget=wasm32-emscripten`. This produces a runnable web page in `zig-out/web`. The first build fetches and installs emscripten, which needs Python 3. Running with `-Dtarget=wasm32-emscripten` serves the page locally.

ROMs opened in the page are kept in the browser, along with their saves and gez config/state.

## Android

The app is a Gradle project, which builds gez with Zig for arm64 and x86_64 devices running Android 10 or later. It needs JDK 21 and the Android SDK and NDK, which [mise](https://mise.jdx.dev) can install from `src/mobile/mise.toml`:

```sh
cd src/mobile
mise install   # JDK 21 and Google's android CLI
mise run prep  # the SDK packages gez builds with, in ~/Android/Sdk
```

Gradle finds the SDK with `ANDROID_HOME`, or `sdk.dir` in `src/mobile/android/local.properties`. Then, in `src/mobile/android`:
```sh
./gradlew assembleDebug  # the APK, in build/outputs/apk/debug
./gradlew installDebug   # onto the phone adb is connected to
```

`assembleRelease` and `installRelease` build a release version, which is signed with the debug key.

## iOS

The app is an Xcode project, which builds gez with Zig for iPhones and iPads running iOS 18 or later. It needs Xcode, and Zig on `PATH` or in Homebrew's `/opt/homebrew/bin`. Open `src/mobile/ios/gez.xcodeproj` and run it in a simulator, or on a device with your own team picked under Signing & Capabilities.

Releases are not signed. Use [SideStore](https://sidestore.io) or [AltStore](https://altstore.io) to install and sign with your Apple ID.

## As a library

The emulator itself is the `gez` module, without any of the frontend dependencies:
```sh
zig fetch --save git+https://code.hosaka.cc/hosaka/gez
```
```zig
const gez = b.dependency("gez", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("gez", gez.module("gez"));
```

## Tests

A bunch of test ROMs are included in [roms/test/](roms/test/README.md):
```sh
zig build test-roms # full test suite
zig build headless -- roms/test/blargg/halt_bug.gb # single ROM results
```

# Configuration

## Files

Config file is read from `config.zon` in gez config directory. When a config is not given a default is applied. Settings passed with the CLI args will take precedence. What gez remembers between runs is kept in `state.zon` in its state directory.

| | Directory | State |
|-|-|-|
| Linux | `$XDG_CONFIG_HOME/gez` or `~/.config/gez` | `$XDG_STATE_HOME/gez` or `~/.local/state/gez` |
| Windows | `%APPDATA%\gez` | `%LOCALAPPDATA%\gez` |
| macOS | `~/Library/Application Support/gez` | `~/Library/Application Support/gez` |

### Fonts
Roboto Mono is built in. Additional fonts can be added to the `share/gez/resources/fonts` directory next to `bin/gez`, or `resources/fonts` in the config directory for `gez.app`. Any other `.ttf` or `.otf` font in this dir can be picked in Settings.

### Themes
Gez supports custom themes. They go in the `themes` directory in the config directory and can be picked under Theme in Settings. Variant then picks the theme Light or Dark variant while System following the desktop. In `config.zon` a theme is set by its file name, for example `.settings = .{ .theme = "noctalia" }` will pick `themes/noctalia.zon`.

A theme uses raygui style colours as `0xRRGGBBAA` for its `.light` and `.dark` variants, when only one variant is specified, it is used in both modes. This is the Default theme light variant on its own:

```zig
.{
    .light = .{
        .background = 0xf5f5f5ff, // the window, rail and drop-downs
        .base_normal = 0xc9c9c9ff, // the bezel around the screen
        .border_normal = 0x838383ff, // outlines and slider tracks
        .text_normal = 0x686868ff,
        .base_focused = 0xc9effeff, // a button under the pointer, and Save
        .border_focused = 0x5bb2d9ff,
        .text_focused = 0x6c9bbcff,
        .base_pressed = 0x97e8ffff, // a button held down or picked
        .border_pressed = 0x0492c7ff,
        .text_pressed = 0x368bafff,
        .led = 0xe62937ff, // the power LED, optional
        .text_error = 0xe62937ff, // optional
    },
}
```

# AI Use

> | How | Why |
> | :--- | :--- |
> | ![AI:W](https://github.com/jdonszelmann/0rwx.com/blob/main/static/50x50/AI-W-50x50.png?raw=true) | [AI:W](http://0rwx.com) **As of commit `4d3f923f51` gez is written with LLM assistance. I read/modify the code when necessary and steer the agent.** |

# Credits

- [SameBoy](https://github.com/LIJI32/SameBoy) DMG bootrom by Lior Halphon, [MIT](licenses/sameboy.txt)
- [clay](https://github.com/nicbarker/clay) UI layout by Nic Barker, [zlib](https://github.com/nicbarker/clay/blob/main/LICENSE.md)
- [miniaudio](https://github.com/mackron/miniaudio) sound playback by David Reid, [public domain or MIT-0](https://github.com/mackron/miniaudio/blob/master/LICENSE)
- [nanosvg](https://github.com/memononen/nanosvg) SVG parser and rasterizer by Mikko Mononen, [zlib](https://github.com/memononen/nanosvg/blob/master/LICENSE.txt)
- [raylib](https://github.com/raysan5/raylib) windowing, input and drawing by Ramon Santamaria, [zlib](https://github.com/raysan5/raylib/blob/master/LICENSE)
- [zig-clap](https://github.com/Hejsil/zig-clap) command line parsing by Jimmi Holst Christensen, [MIT](https://github.com/Hejsil/zig-clap/blob/master/LICENSE)

# Mirrors
This repository is hosted on <img src="https://codeberg.org/delightful-commons/delightful-humane-design/raw/branch/main/logo/forgejo.svg" width="16"/>[Forgejo](https://code.hosaka.cc/hosaka/gez) which mirrors to the following git forges:
- [<img src="https://codeberg.org/delightful-commons/delightful-humane-design/raw/branch/main/logo/codeberg.svg" width="16"/>](https://codeberg.org/hosaka/gez) - https://codeberg.org/hosaka/gez
- [<img src="https://codeberg.org/delightful-commons/delightful-humane-design/raw/branch/main/logo/github.svg" width="16"/>](https://github.com/hosaka/gez) - https://github.com/hosaka/gez

