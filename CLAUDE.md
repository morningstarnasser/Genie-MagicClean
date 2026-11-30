# Genie MagicClean

Native macOS app (SwiftUI, Swift 6) for data recovery, disk imaging, cleanup, drive health
and formatting. UI language is German; code, comments and README are English.

## Commands

```sh
xcodegen generate                                  # project.yml -> GenieMagicClean.xcodeproj (not committed)
cd Packages/GenieMagicCleanCore && swift test           # engine tests, about 20 s
scripts/e2e.sh                                     # XCUITest against the built app, about 90 s
scripts/release.sh [--install]                     # Release build, signed
```

## Architecture

- `Packages/GenieMagicCleanCore` has no UI and holds all logic. Functions are synchronous and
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
- `scripts/e2e.sh` builds the app under test with `APP_BUNDLE_ID=….e2e`. XCUITest terminates
  every running app with the target's bundle identifier, which once ended a person's scan.
- Launch arguments starting with `uiTest` are test hooks (`uiTestImage`, `uiTestOutput`,
  `uiTestDark`, `uiTestReadDelay`, `uiTestWindowWidth`, `uiTestWindowHeight`). Do not give them user-facing behaviour.
- UI tests need the screen to themselves. If another automation session or a person brings a
  different app to the front, clicks land there and tests fail at random places. Check the
  screen recording in `~/Library/Caches/GenieMagicClean-e2e/e2e.xcresult` before suspecting the app.
- Test builds live in `~/Library/Caches/GenieMagicClean-e2e`, not in the project. A runner built
  inside Desktop or Documents triggers a macOS folder-access prompt that blocks the run.
- Never use `.fixedSize(horizontal: false, vertical: true)` on text outside a scroll view. Its
  minimum height at a narrow width is huge, the window cannot grow to it, and the whole content
  is shifted out of view. This shipped once and hid every control after stopping a scan.
- The window's minimum size stays small (900 × 560). Views adapt to `AppModel.windowWidth`
  instead of raising the minimum; a restored window is not resized to a larger minimum.
- Every phase of a scan must report progress, also the directory walk before any sector is
  read. A silent phase looks like a drive that stopped answering.
- A cluster is only read as a directory after `looksLikeDirectory` accepts it. The cluster of
  a deleted folder is often reused by a file; parsed as entries it yields bogus folders that
  point all over the drive.
- Never call into the file system of an external volume from the app's process (`statfs`,
  `isWritableFile`, directory listings at launch). When the volume's driver hangs, the call
  never returns and the process cannot be quit, even with SIGKILL; the stuck instance then
  blocks every new launch. Ask `diskutil` through `Shell.run`, which has a timeout.
- The app has a single `Window` scene. Closing it quits the app.
- Reads from a real device go through `HelperBlockSource`: the blocking `pread` runs in a
  helper process (the app's own executable started with `--block-reader`). A read stuck in a
  failing drive cannot be interrupted and makes its process unkillable. Never read a device
  directly in the app's process.
- A failed read must surface. Directory code may treat an unreadable cluster as empty, but the
  scan checks `RecordingSource.failure` and throws, after handing over what it found.
- What to look for (`RecoveryModel.kinds`) is chosen before the scan and passed to the engine.
  Unwanted kinds are not spot-checked at all, and the signature search still steps over them
  as whole files. The tiles sit above the drive list, never below it.
