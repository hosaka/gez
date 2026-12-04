# CI

Workflows run in `node:24-bookworm` image with the tools from `mise.toml` and `mise.ci.toml`. Using Bookworm because, the Linux build needs at least the glibc it was built against, 2.36.

| Workflow | Runs on | Runs what |
|---|---|---|
| `build.yml` | push to `main`, every PR | lints, checks the pending release notes, runs the tests and test ROMs, and builds all packages |
| `release.yml` | manual dispatch on `main` | bumps the version from the release notes, builds the packages and publishes releases |

**Release notes:** run `changie new` and commit the fragment it writes to `.changes/unreleased/` with the change it describes. `Added`, `Changed`, `Deprecated` and `Removed` bump the minor version, `Fixed` and `Security` bump the patch. Nothing bumps major; 1.0 is a deliberate `major` dispatch.

**Backfilling the mirror:** put that release's archives in an empty directory and run `TOKEN=... sh .forgejo/scripts/publish-release.sh github vX.Y.Z <dir>` from a checkout that has the tag.
