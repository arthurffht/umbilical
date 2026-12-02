# Phases 5 and 6: macOS, native helpers, speed, a better plugin (-> v0.4)

Roadmap phases 5 (macOS on Apple Silicon) and 6 (speed at any size), done together with a full review of the code
and the Studio plugin. This file is the working plan and the log of results.

## Decisions (2026-12-02)
- **Native helpers, one per OS, in the language native to it.** `umbilical-native` does what Lune cannot: file
  watching, launching Studio hidden without stealing focus, opening files in the user's editor.
  - Windows: **Zig** (pinned toolchain downloaded by `scripts/native.luau`, no Visual Studio needed; Win32 calls
    directly: ReadDirectoryChangesW, CreateProcess, EnumWindows). Replaces the C# watcher compiled with csc.exe
    and `studio-hidden.ps1` (PowerShell takes about 0.5 s to start).
  - macOS: **Swift** (FSEvents, NSWorkspace/NSRunningApplication), built with swiftc on the macOS CI runner,
    arm64, ad hoc signed.
  - Same command-line contract on both, embedded in `umbilical` (written to the cache folder on first use, named
    by hash), so the release stays one file per platform.
- Lune/Luau stays the core (docs/spike.md): native code only where an OS API is needed.
- Studio tests take a machine-wide lock (`tests/lib/studio_lock.luau`): checkouts share Studio's plugin folder.

## Native helper contract (`umbilical-native <command>`)
- `watch <root>...`: prints `ready`, then one line per change `<Kind>|<absolute path>` with Kind `Created`,
  `Changed`, `Deleted`, `Renamed` (old and new path as two lines) or `Overflow|<root>`; exits when stdin closes.
  Same lines as the C# watcher, so `src/lib/watcher.luau` keeps its parser.
- `studio <studio exe or app> <args>...`: starts Studio without showing or focusing its windows (the behaviour of
  `tests/studio/studio-hidden.ps1`), prints the process id, waits for it, exits with its code.
- `open <file> [line]`: opens a file in the user's editor (`UMBILICAL_EDITOR`, else VS Code if installed, else the
  OS default).

## Work items
| # | Item | Who | Status |
|---|---|---|---|
| 1 | Native helpers: Zig (Windows) and Swift (macOS) sources, `scripts/native.luau`, embedding, Windows switch | E | done (Windows); Swift unverified on macOS |
| 2 | Platform layer and macOS: paths, Studio, plugin folder, settings, cache; CI and release matrix (windows-latest, macos-14) | E | after 1 |
| 3 | Speed (phase 6): `tests/bench.luau`, profiling, incremental snapshot in serve | E | |
| 4 | Plugin: port bug, bug audit, interface and design, new features, Studio tests | E | |
| 5 | Bug hunt over the whole code base (read only), then fixes (`docs/phase5-review.md`) | Claude Sonnet review, E fixes | review done (25 findings); fixes in batches A and B |
| 6 | Review, mutations, docs, release v0.4.0 | P | |

## Gates
- Windows: `lune run scripts/check.luau --exe --studio` and `lune run tests/parity.luau --corpus --strict` green.
- macOS: the CI job on macos-14 runs the full check, parity and serve tests with the Swift helper.
- Speed: build and sourcemap equal to or faster than Rojo 7.7.1 on every corpus project (Lune's start-up of about
  47 ms documented if it keeps a small project slower); change-to-patch p95 under 100 ms on a generated 5,000-file
  project.
- Plugin: every new feature and fixed bug has a step in `tests/studio.luau` (real hidden Studio).
- Not verifiable here: Studio on a Mac. Decided (2026-12-02): GitHub-hosted macOS runners (Apple M1, free for public
  repositories) run every non-Studio test on each push; the Studio tests run on a rented cloud Mac once per release.

## Results (2026-12-02)
- **Item 1, native helper.** Windows: `native/windows/main.zig`, Zig 0.17.1 (downloaded and sha256-checked by
  `scripts/native.luau`), `-O ReleaseSmall`: a 67 KB `umbilical-native.exe`, embedded in `src/generated/native.luau`
  and extracted to `%LOCALAPPDATA%\Umbilical\umbilical-native-<hash>.exe`. Measured by `tests/native.luau`: 0.73 ms
  median event latency, no idle CPU over 5 s, 5.05 MB of RAM (the C# watcher used 13 MB), 2,000 of 2,000 events in
  a burst without overflow, non-ASCII paths, file and folder renames, exit on stdin close, `studio` and `open`.
  `check.luau --exe` and `tests/studio.luau` (source and exe) green. macOS (`native/macos/main.swift`): not compiled
  yet, item 2 builds and tests it on the macOS runner.
