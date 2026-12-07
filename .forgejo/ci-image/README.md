# gez CI image

What `build.yml` and `release.yml` build in: Debian Bookworm with Node, the libraries the Linux build needs, Zulu 21 and the Android SDK and NDK. Zig and the other tools still come from `mise.toml`. It's built and pushed by hand, as it changes only when one of the dependencies or the build process itself changes.

## Build and push

```sh
podman build -t code.hosaka.cc/hosaka/gez/ci:0.1.0 .forgejo/ci-image
podman login code.hosaka.cc
podman push --digestfile digest code.hosaka.cc/hosaka/gez/ci:0.1.0
```

Docker works the same way, and prints the digest. Both workflows pin the image as `ci:<tag>@<digest>` in `container.image`, so put the new one there.

## What's pinned

| Pin | Value | Why |
|---|---|---|
| Base | `node:24-bookworm`, by digest | The Linux build needs at least the glibc it was built against, 2.36, and `actions/checkout` and `actions/cache` need Node |
| JDK | Zulu `21.54.201`, by SHA-256 | The one `src/mobile/mise.toml` has |
| cmdline-tools | `17093898` (24.0), by SHA-1 | Google only gives a SHA-1 for it |
| Platform tools | latest | Gradle installs them on every run when they're missing |
| Platform | `platforms;android-37.0` | `android-compileSdk` in `src/mobile/android/gradle/libs.versions.toml` |
| Build tools | `37.0.0` | `android-buildTools`, also has `apksigner` |
| NDK | `30.0.16248370` | `android-ndk` |
