# Phase 6: every platform, no crashes (-> v0.6)

Roadmap phase 6 ([roadmap](roadmap.md)). This file is the working plan and the log of results.

## Decisions (2026-12-08)
- **No hardware: CI is the only test bed.** The maintainer has a Windows x64 PC with Studio and nothing else. Every
  other target is built and tested on GitHub's runners of that kind (`windows-11-arm`, `macos-15`,
  `macos-15-intel`, `ubuntu-latest`, `ubuntu-24.04-arm`) and is called experimental in the release notes and the
  README until someone runs it with Studio. The roadmap's manual Vinegar check is dropped from the gate.
- **Linux native helper in Zig**, like Windows (raw syscalls, static musl binary, about 80 KB): inotify with one
  watch per folder, polling where events do not arrive (statfs types of NFS, SMB/CIFS, 9P for WSL's `/mnt`, FUSE,
  NTFS), at the watch limit, or with `UMBILICAL_WATCH=poll` (`UMBILICAL_POLL_MS`, default 300). Same output lines
  as on Windows and macOS. The status icon's state model moved to `native/common/tray_state.zig`; Linux has no
  status icon (`tray` answers `unavailable`).
- **Studio on Linux** means Studio under WSL (the Windows profile's `%LOCALAPPDATA%`), Vinegar (native and Flatpak)
  or Wine; `UMBILICAL_STUDIO_PLUGINS` overrides the plugins folder everywhere. No hidden Studio on Linux:
  `test --hidden` says so; `test --cloud` (phase 7) will be the Linux path.
- **Only Claude works on this phase** (the user's choice on 2026-12-08); the Rojo bug suite was started by the
  Gemini executor and finished by the planner.

## Gate (2026-12-08)
- CI green on all six targets (check with `--exe`: parity, serve, watch, MCP and Rojo bug suite tests): yes, run
  48082814232 on commit 729e55a.
- The Rojo bug suite green: yes, 23 Rojo bugs, one expected failure (#1336 in serve, needs phase 9).
- One hour of churn with no crash on Windows, macOS and Linux: yes, on all six runners (see Soak).
- `rokit install` on each target: the release workflow's `install` job, so it is checked when v0.6.0 is published.

## Rojo bug suite (`tests/rojobugs.luau`)
Each case reproduces an open Rojo 7.7.1 bug (checked open on 2026-12-08) against `build` or `serve` (a Lune client
mirrors the tree, as in `tests/serve.luau`). It runs in `check`, with and without `--exe`, in about 60 s.

| Rojo issue | What the case does | Result |
|---|---|---|
| #1307 | BOM in project, `.model.json`, `init.meta.json`, JSON module | fixed (`jsonc.luau` strips it) |
| #1356 | `"Color3uint8": [91, 154, 76]`, explicit and implicit | fixed (`values.luau`) |
| #1017 | Tags in `.model.json` and `init.meta.json` | passed already |
| #1318 | U+E002 (Robux sign) and emoji in names and text, `.rbxl`, `.rbxlx`, serve | passed already |
| #1219 | StyleSheet with a StyleRule in `.rbxmx`, build and serve | passed already |
| #1332 | property removed from `.model.json` is reset while serving | passed already |
| #1292 | `PrimaryPart` kept and retargeted while editing `.model.json` | passed already |
| #1309, #1338, #1305 | delete scripts, a folder right after creating it, a required `$path`, restore it | passed already |
| #640 | rename `shared` to `Shared` while serving (on Windows in a case-sensitive folder) | fixed for Linux: the new name was lost (`incremental.luau`, found by the Linux runners) |
| #1359 | nested project whose `$path` leaves its folder with `..` | passed already |
| #1190 | `$path` to another project file: edits update the instance in place | passed already |
| #1300 | files in new nested folders after `serve` starts | passed already |
| #1235 | `.model.jsonc` with comments and `ClassName`, build and serve | passed already |
| #1336, #1357 | TweenInfo (Studio's bytes from the issue) and InstanceHandle attributes kept by builds, `.rbxmx` and `.rbxm` | fixed: `.rbxmx` with `<?xml ...?>` was refused |
| #1336 (serve) | the StyleSheet's other attributes reach the plugin | **expected failure**: Lune cannot decode the attributes, so serve sends none; needs models as rbxm bytes (phase 9) |
| #1324, #1346, #1377 | 4 s of random file churn (about 250 changes, a nested project vanishing), then equal to a fresh snapshot | passed already |
| #1136 | a 10,000-part model added, changed and deleted while serving | passed, now 2.7 s per step (was 10.7 s) |
| #392, #278 | a folder linked into `src` (a junction on Windows, a symbolic link elsewhere): build, and serve sees edits through the link and in its target | fixed: serve missed both (events arrive under the target's path) |
| #392 (loop) | a folder linked into its own parent | fixed: `build` failed with a localized system error and a stack trace; now one line names the endless path |

Not covered yet:
- **#1312 (Mass 0 on parts from old models):** Umbilical writes the same bytes as Rojo 7.7.1 for the issue's
  repro. Likely cause, from the issue's files: the source MeshPart has no `InertiaMigrated`, and rbx-dom's default
  (`true`) tells Studio to trust the cached `UnscaledVolume` default (about 1e-18); Rojo 7.5.1, which the issue
  says works, wrote `false` and NaN. In a hidden Studio (2026-12-08) a place built by Umbilical from the
  repro shows `Ball.Mass` 23.070, with `InertiaMigrated` true or false: loading a place is fine. The issue's path,
  inserting the built `.rbxm` into Studio, cannot be scripted through RunScript (`InsertService:LoadLocalAsset`
  needs the RobloxScript capability), so it stays unverified; a fix (write `false` when the file lacks the
  property) needs a reader of the binary file's property names and that check.
- **#1347 (ExpandedTerrain):** needs Studio to see the terrain; not reproduced.

## Case-only renames on Linux (rojo#640)
The Linux runners failed the #640 case: after `shared` became `Shared`, the served tree had no folder at all.
Paths are keyed in lower case (right on Windows and macOS), so inotify's two events, the old and the new name, both
hit the `shared` node; only that node was read again, under its old name, which no longer exists on a
case-sensitive file system, and its parent never listed the new one. Now an event whose file name is spelled
differently from the node's also re-reads the parent folder. Windows can turn on case sensitivity per folder
(`fsutil file setCaseSensitiveInfo`, no administrator needed), so a unit test replays inotify's events there: it
fails without the fix (no children) and passes with it. The Windows watcher's own events did not show the bug.

## Linked folders (Rojo #278, #392)
Builds always followed links. `serve` did not see changes in a linked folder: Windows reports them under the
target's path (ReadDirectoryChangesW does not enter junctions), macOS too (FSEvents reports real paths), and the
target may be outside every watched folder. Now `watcher.start` takes the folders of the project's files, asks the
helper's new `realpath` command (one path per line on stdin, the canonical path or an empty line on stdout:
`GetFinalPathNameByHandleW`, `/proc/self/fd`, `realpath(3)`) which of them resolve elsewhere, also watches targets
outside the watched folders, and reports each event under the target's path again under the project's path. Links
made while serving are followed after the watcher restarts. A folder linked into its own parent makes `build` fail
with one line (`too many links in a row`) instead of the system's error and a stack trace, and the Linux helper no
longer walks such a loop: with two of them, inotify's walk doubled at each of its 128 levels; the polling mode's
walk now stops at a folder it is already inside.

Found on the way: Lune's `process.exec` with `stdio.stdin` sometimes gives the child no input while other processes
run (11 of 40 calls with six `serve` processes running; 0 of 40 with `process.create`, `stdin:write` and
`stdin:close`).

Found while reading the watcher for this: the folders to watch outside the project were worked out from the
relevant paths in lower case. On Windows and macOS that finds the same folders; on Linux `/home/Ana/Shared` in
lower case does not exist, and its nearest existing ancestor was watched instead, as far up as `/home`. They now
come from the paths as the project spells them (`watcher.relevantPaths`); a unit test checks the spelling and fails
on the old code.

## Soak (`tests/soak.luau`, `.github/workflows/soak.yml`)
Random churn against `serve` (scripts, folders, meta and model files, JSON, `.rbxm`, moves, a nested project that
vanishes) in rounds of 30 s; after each round the server must answer, report no error and equal a fresh snapshot.
The workflow runs it for an hour on all six runners when a `soak/**` branch is pushed. Locally (Windows x64, one
minute): 2,373 changes in 4 rounds, the server caught up within 0.18 s each time, no failure.

The first runs on the Linux runners stopped at once: `serve` of the soak project failed with "No such file or
directory" and a stack trace. The project has `inner/lib/Init.luau`; the cached listings compared names without
case, so the folder was taken for a script whose `init.luau` does not exist on a case-sensitive file system. Rojo
on Linux makes `Init.luau` a module named Init, and so does Umbilical now (`vfs.fold`: lower case on Windows and
macOS, exact on Linux; a unit test checks both shapes, the Linux one against Rojo's rule and, on Windows, with the
comparison forced exact). File reads in the middlewares now go through `vfs.readFile`, whose error names the file,
and `main` drops Lune's stack trace from any error it prints.

One hour on each runner (2026-12-08, commit 729e55a, the compiled executable), every round checked against a fresh
snapshot:

| Runner | Changes | Rounds | Slowest catch-up | Failures |
|---|---|---|---|---|
| windows-latest (x64) | 171,487 | 112 | 0.14 s | 0 |
| windows-11-arm | 164,995 | 112 | 0.21 s | 0 |
| macos-15 (Apple Silicon) | 208,622 | 112 | 0.14 s | 0 |
| macos-15-intel | 236,181 | 112 | 0.29 s | 0 |
| ubuntu-latest (x64) | 262,079 | 113 | 0.08 s | 0 |
| ubuntu-24.04-arm | 262,088 | 113 | 0.09 s | 0 |

## Rokit on every target
The release workflow's `install` job runs after a tag is published: on each of the six runners it installs the new
version with Rokit (`rokit install --no-trust-check` in a folder whose `rokit.toml` names it), checks
`umbilical --version` and builds the `full` fixture with it. Rehearsed locally on Windows x64 with 0.5.0.

## No crash on input
The suite's last case writes 19 broken files while serving, one at a time (truncated and empty JSON in every JSON
kind, a wrong property type, unknown classes and properties, broken TOML, YAML and CSV, garbage and empty `.rbxm`,
truncated `.rbxmx`, invalid UTF-8 in `.luau` and `.txt`, broken `init.meta.json`, nested projects with a missing
`$path` or invalid JSON), builds each one, and deletes it again. Required: the server answers, every error names
the file and carries no Lune stack trace, and the tree is back after the deletion. One defect found and fixed: a
`.model.json` with a class unknown to Lune's database made `build` fail with a stack trace, while Rojo writes the
class as it is. `dom.luau` now creates such instances through Lune's XML reader, and the output is byte-identical
to Rojo's in `.rbxl` and `.rbxlx`.

## Measurements
- `serve` on a 10,000-part binary model (`build/prof/`, Windows x64): `encodeNode` 9.2 s -> 2.2 s for a model
  with sparse properties, 9.0 s -> 2.8 s for one with every property set; snapshot 110 ms, JSON 100 to 200 ms.
  Cause: a Lune property read costs about 3.3 µs, and 18 µs when it fails (properties without a default), and each
  part read about 67 properties twice (instance and default). Now: defaults once per class, properties whose type
  the wire cannot carry skipped, failing properties probed once per class in binary models (where all instances of
  a class have the same properties). The encoded tree is byte-identical before and after for the 32 model files in
  Rojo's tests, Umbilical's fixtures and the issue repros.
- A 50,000-instance project (1,000 folders of 49 scripts, Windows x64 with Defender on, measured once by hand:
  writing the files takes about 2 minutes here, too slow for `check`): `build` 14.3 to 15.4 s against Rojo 7.7.1's
  18.3 s, the same bytes; almost all of it is reading the files (snapshot 14 to 16 s, writing the place 2 s).
  `serve` is ready in about 20 s; an edit reaches the client in 36 to 51 ms, a new file in 74 ms.

## Studio panel and README (2026-12-08)
The user asked for a cleaner, simpler panel that adapts to its size and uses Roblox's new UI APIs, and for a README
with current pictures.

- **Panel (`plugin/UI.luau`, rewritten):** one StyleSheet linked to the panel: design tokens (attributes worked out
  from the Studio theme, rewritten on `ThemeChanged`), rules by class, tag and name with hover and press
  transitions, and three StyleQuery layouts on the panel's size: Tiny (under 250 px wide: icon tabs, no
  timestamps), Short (under 520 by 300 px: status and details only), Wide (520 px and wider: details beside the
  feed). Code never sets a styled property (it would win over the style); state is shown with tags (`u-focused`,
  `u-invalid`, tones). One callout with one action replaces the banners; redraws are deferred and batched, and
  only the visible tab is drawn. The public interface (`UI.create`, view model, callbacks) is unchanged, and the
  Studio suite checks the layouts through `GetStyled`.
- **Found while capturing it:** wrapped labels in horizontal lists stayed one line high, rows in the scrolling
  lists overflowed by the padding and the scroll bar, the Short layout's threshold (230 px) let the feed overlap
  the footer at 234 px, and "0 ms" read oddly (now "<1 ms"). Each was measured in a hidden Studio
  (`build/exp-run.luau`) before the fix; see [Facts learned](facts.md) for the rules learned.
- **Pictures:** `scripts/screenshots.luau` (Windows) builds a demo project, serves it, starts a visible Studio parked
  off screen (`scripts/capture-window.ps1 -Park`; Studios already running are never touched) and plays scenes
  through `tests/studio/screens.luau`: port switch, five edits, theme, tabs, an apply error (a 200,000-character
  script) and pause. It captures the panel alone, without the window frame, in both themes (`assets/screens/`),
  with `serve`'s and `status`'s real output. `scripts/readme-art.luau` draws the flow diagram (SVG) and renders
  the banner and the panel gallery with a headless Chrome or Edge (`assets/readme/`).
