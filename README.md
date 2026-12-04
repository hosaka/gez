# gez

Gameboy Emulator in Zig!

# Build

## Dependencies

On Linux gez opens a Wayland window by default. `-Dlinux-display=x11` builds it for X11 instead,
and `-Dlinux-display=both` builds in both, with the window opening on Wayland when the session has
it and on X11 otherwise. Each needs only its own libraries, as well as OpenGL.

On Void Linux:
```bash
# Wayland, the default
xbps-install -Su libglvnd-devel wayland-devel libxkbcommon-devel

# X11, with -Dlinux-display=x11
xbps-install -Su libglvnd-devel libX11-devel libXrandr-devel libXinerama-devel libXi-devel libXcursor-devel
```

When building with `-Dlinux-display=both` install all of the above.

## Web

`zig build -Dtarget=wasm32-emscripten` builds gez into a page in `zig-out/web`. The first build
fetches and installs emscripten, which needs Python 3. `zig build run -Dtarget=wasm32-emscripten`
serves the page on http://localhost:8080.

ROMs opened in the page are kept in the browser, along with their saves and gez config/state.

## Configuration

### Config and state

Config file is read from `config.zon` in gez config directory. When a config is not given a default is applied. Settings passed with the CLI args will take precedence. What gez remembers between runs is kept in `state.zon` in its state directory.

| | Config | State |
|-|-|-|
| Linux, BSDs | `$XDG_CONFIG_HOME/gez` or `~/.config/gez` | `$XDG_STATE_HOME/gez` or `~/.local/state/gez` |
| Windows | `%APPDATA%\gez` | `%LOCALAPPDATA%\gez` |
| macOS | `~/Library/Application Support/gez` | `~/Library/Application Support/gez` |

### Fonts
Roboto Mono is built in. Additional fonts can be added to the `share/gez/resources/fonts` directory next to `bin/gez`. Any other `.ttf` or `.otf` font in the this dir can be picked in Settings.

## As a library

The emulator itself is the `gez` module, without any of the frontend dependencies:
```bash
zig fetch --save git+https://code.hosaka.cc/hosaka/gez
```
```zig
const gez = b.dependency("gez", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("gez", gez.module("gez"));
```

## Tests

A bunch of test ROMs are included in [roms/test/](roms/test/README.md):
```bash
zig build test-roms # full test suite
zig build headless -- roms/test/blargg/halt_bug.gb # single ROM results
```

# Credits

- [SameBoy](https://github.com/LIJI32/SameBoy) DMG bootrom by Lior Halphon, [MIT](src/core/bootroms/LICENSE-SameBoy)
- [clay](https://github.com/nicbarker/clay) UI layout by Nic Barker, [zlib](https://github.com/nicbarker/clay/blob/main/LICENSE.md)
- [miniaudio](https://github.com/mackron/miniaudio) sound playback by David Reid, [public domain or MIT-0](https://github.com/mackron/miniaudio/blob/master/LICENSE)
- [nanosvg](https://github.com/memononen/nanosvg) SVG parser and rasterizer by Mikko Mononen, [zlib](https://github.com/memononen/nanosvg/blob/master/LICENSE.txt)
- [raylib](https://github.com/raysan5/raylib) windowing, input and drawing by Ramon Santamaria, [zlib](https://github.com/raysan5/raylib/blob/master/LICENSE)
- [zig-clap](https://github.com/Hejsil/zig-clap) command line parsing by Jimmi Holst Christensen, [MIT](https://github.com/Hejsil/zig-clap/blob/master/LICENSE)
