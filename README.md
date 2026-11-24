# gez

Gameboy Emulator in Zig!

# Build

## Dependencies

On Void Linux:
```bash
xbps-install -Su libXrandr-devel libXinerama-devel libXi-devel libXcursor-devel
```

## Tests

A bunch of test ROMs are included in [roms/test/](roms/test/README.md):
```bash
zig build test-roms # full test suite
zig build headless -- roms/test/blargg/halt_bug.gb # single ROM results
```
