# CI

Workflows build in [gez's own image](./ci-image), which has the Android SDK and NDK on top of Bookworm, with the tools from `mise.toml` and `mise.ci.toml`.

| Workflow | Runs on | Runs what |
|---|---|---|
| `build.yml` | push to `main`, every PR | lints, checks the pending release notes, runs the tests and test ROMs, and builds all packages |
| `release.yml` | manual dispatch on `main` | bumps the version from the release notes, builds the packages and publishes releases |

**Release notes:** run `changie new` and commit the fragment it writes to `.changes/unreleased/` with the change it describes. `Added`, `Changed`, `Deprecated` and `Removed` bump the minor version, `Fixed` and `Security` bump the patch. Nothing bumps major; 1.0 is a deliberate `major` dispatch.

**Release key:** `release.yml` signs the APK with the keystore in the `GEZ_KEYSTORE_BASE64` secret, its password in the `GEZ_KEYSTORE_PASSWORD` secret and its alias in the `GEZ_KEY_ALIAS` variable. To sign with it locally, `src/mobile/android/keystore.properties` has the same, as `storeFile`, `storePassword` and `keyAlias`.

**Backfilling the mirror:** put that release's archives in an empty directory and run `TOKEN=... sh .forgejo/scripts/publish-release.sh github vX.Y.Z <dir>` from a checkout that has the tag.
