# MagicClean Pro

Native macOS app (SwiftUI, Swift 6) for data recovery, disk imaging, cleanup, drive health
and formatting. UI language is German; code, comments and README are English.

## Commands

```sh
xcodegen generate                                  # project.yml -> MagicCleanPro.xcodeproj (not committed)
cd Packages/MagicCleanCore && swift test           # engine tests, about 20 s
scripts/e2e.sh                                     # XCUITest against the built app, about 90 s
scripts/release.sh [--install]                     # Release build, signed
```

## Architecture

- `Packages/MagicCleanCore` has no UI and holds all logic. Functions are synchronous and
  `nonisolated`; they check `Task.isCancelled` and report progress through a callback.
- `App/` is main-actor by default (`SWIFT_DEFAULT_ACTOR_ISOLATION`). Blocking work runs
  through `Background.run`, progress comes back over an `AsyncStream`.
- One `@Observable` model per area, owned by `AppModel`.

## Rules that must hold

- Destructive operations take a `SafetyPolicy.Clearance`. Never call `diskutil eraseDisk`
  or `secureErase` from anywhere else, and never loosen the policy without tests.
- Tests only work on disk images they create themselves.
- The XCUITest runner is sandboxed and cannot run `hdiutil` or `diskutil`. Disk setup and
  read-back live in `scripts/e2e.sh`, which passes a manifest to the tests.
- An `accessibilityIdentifier` on a container overrides the identifiers of its children.
  Put identifiers on leaf views.
- Toolbar items can collapse into the overflow menu. Actions tests click belong in the content.
- Controls a person clicks must not sit below content that loads late. The drive list arrives
  after launch; anything under it jumps and a click lands on the wrong row. Scan controls
  live in a `safeAreaInset` bar for that reason.
- A deep scan is bound by device read speed. Do not add reads: parse candidates from the chunk
  in memory (`ByteReader.adopt`) and use the small-window reader for spot checks.
- `scripts/e2e.sh` builds the app under test with `MC_BUNDLE_ID=….e2e`. XCUITest terminates
  every running app with the target's bundle identifier, which once ended a person's scan.
- Launch arguments starting with `uiTest` are test hooks (`uiTestImage`, `uiTestOutput`,
  `uiTestDark`, `uiTestSlowScan`). Do not give them user-facing behaviour.
- UI tests need the screen to themselves. If another automation session or a person brings a
  different app to the front, clicks land there and tests fail at random places. Check the
  screen recording in `build/e2e.xcresult` before suspecting the app.
