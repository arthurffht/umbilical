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
| 5 | Bug hunt over the whole code base (read only), then fixes | Claude Sonnet review, E fixes | |
| 6 | Review, mutations, docs, release v0.4.0 | P | |

## Gates
- Windows: `lune run scripts/check.luau --exe --studio` and `lune run tests/parity.luau --corpus --strict` green.
- macOS: the CI job on macos-14 runs the full check, parity and serve tests with the Swift helper.
- Speed: build and sourcemap equal to or faster than Rojo 7.7.1 on every corpus project (Lune's start-up of about
  47 ms documented if it keeps a small project slower); change-to-patch p95 under 100 ms on a generated 5,000-file
  project.
- Plugin: every new feature and fixed bug has a step in `tests/studio.luau` (real hidden Studio).
- Not verifiable here: Studio on a Mac (no Mac with Studio available yet).

## Results (2026-12-02)
- **Item 1 (native helper `umbilical-native`)**:
  - Windows (`native/windows/main.zig`, Zig `0.17.1`, sha256 `b03f477a1943673e02aca0f570e8030dffd536ce1f45cbc4d3326ec31159562e`, `-O ReleaseSmall`): `umbilical-native.exe` is `68,608` bytes (`67.0 KB`), embedded in `src/generated/native.luau` and cached under `%LOCALAPPDATA%\Umbilical\umbilical-native-<hash>.exe`.
  - Measured in `tests/native.luau` (Windows): `0.73 ms` median event latency (10 samples), `0.00 ms` idle CPU over 5 s, `5.05 MB` RAM (vs `13 MB` for the old C# watcher), `2,000/2,000` burst events delivered with `0` drops (`overflow=false`), non-ASCII paths, file/folder renames, stdin-close exit, `studio` PID/exit-code forwarding, and `open` (`UMBILICAL_EDITOR`).
  - `lune run scripts/check.luau --exe`: `CHECK OK`; `lune run tests/studio.luau` (source and `--exe`): `STUDIO OK` twice (`hidden=9/5` and `hidden=3/4`, `focusReturned=0`).
  - Not verifiable on Windows: `native/macos/main.swift` compilation (`swiftc`), `codesign`, and FSEvents/NSWorkspace runtime behavior on macOS.
