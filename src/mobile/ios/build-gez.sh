#!/bin/sh
# Builds libgez.a with zig, for the device or the simulator Xcode's building for, into
# $DERIVED_FILE_DIR/zig where the app's linked with it
set -eu

case "$PLATFORM_NAME" in
    iphoneos) target=aarch64-ios ;;
    iphonesimulator) target=aarch64-ios-simulator ;;
    *)
        echo "error: gez isn't built for $PLATFORM_NAME" >&2
        exit 1
        ;;
esac

# Xcode opened from the Dock has a PATH without Homebrew's
PATH="$PATH:/opt/homebrew/bin"
if ! command -v zig > /dev/null; then
    echo "error: gez is built with zig, which isn't on the PATH" >&2
    exit 1
fi

cd "$PROJECT_DIR/../../.."
# a Debug build can't run the Game Boy at full speed on a phone
exec zig build -Dtarget="$target" -Doptimize=ReleaseSafe --prefix-lib-dir "$DERIVED_FILE_DIR/zig"
