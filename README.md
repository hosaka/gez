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

## Configuration

### Fonts
Roboto Mono is built in. Additional fonts can be added to the `share/gez/resources/fonts` directory. Any other `.ttf` or `.otf` font in the this dir can be picked in Settings.

## Tests

A bunch of test ROMs are included in [roms/test/](roms/test/README.md):
```bash
zig build test-roms # full test suite
zig build headless -- roms/test/blargg/halt_bug.gb # single ROM results
```

# Credits

- [SameBoy](https://github.com/LIJI32/SameBoy) DMG bootrom by Lior Halphon, [MIT](src/bootroms/LICENSE-SameBoy)
