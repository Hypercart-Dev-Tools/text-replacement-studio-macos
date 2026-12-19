# GH-6 Verification & Smoke Receipt (2026-12-19)

Change: `scripts/run_ci.sh --release` now runs `macOS/make-app.sh --no-install` and fails unless every SwiftPM resource bundle from the release bin dir is in `Contents/Resources` (and none is in `Contents/MacOS`). Toolchain: Xcode 27.3 (27C47), Swift 6.4, macOS 27.0.1, arm64. Branch base: `cd69b8b` (`main` after merging #5, the `make-app.sh` layout fix; runs were executed on the pre-merge stack at `fb2d11f`, whose `make-app.sh` is byte-identical).

## Main path: full CI command, fresh clone

- Command: `./scripts/run_ci.sh --release --pdda` (the exact command `.github/workflows/ci.yml` runs)
- Result: **exit 0**. Python checks and the synthetic-DB round-trip/lint passed; `swift test` passed (Swift Testing: 65 tests in 8 suites); `swift build -c release` was clean; the packaging step printed `3 resource bundle(s) in Contents/Resources`; PDDA checks passed; `==> All checks passed.`

## Red control: pre-#5 layout

- Setup: `git show fddee4e:macOS/make-app.sh > macOS/make-app.sh` (the version that copies bundles into `Contents/MacOS`).
- Command: `./scripts/run_ci.sh --release`
- Result: **exit 1** at the new step: `error: GRDB_GRDB.bundle is missing from dist/Text Replacement Studio.app/Contents/Resources`. Restored with `git checkout -- macOS/make-app.sh`.

## Adjacent path: rerun over a stale `dist/`

- Setup: the red-control run left `dist/Text Replacement Studio.app/Contents/MacOS/` holding all 3 bundles (the old layout).
- Command: `./scripts/run_ci.sh --release`
- Result: **exit 0**, `3 resource bundle(s) in Contents/Resources`. Afterwards `Contents/MacOS/` contains only the executable, so `make-app.sh`'s `rm -rf "$APP"` clears the stale layout and the check doesn't pass on leftovers.

## Related manual check (#5)

- `./make-app.sh` (with install) on the #5 fix, then `open "/Applications/Text Replacement Studio.app"`: the process was still running after 6 s, with no new crash report. Before #5 it crashed at launch with `Bundle.module` fatalError.
