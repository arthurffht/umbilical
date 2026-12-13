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
- Lune/Luau stays the core ([phase 1 spike](spike.md)): native code only where an OS API is needed.
- Studio tests take a machine-wide lock (`tests/lib/studio_lock.luau`): checkouts share Studio's plugin folder.

## Native helper contract (`umbilical-native <command>`)
- `watch <root>...`: prints `ready`, then one line per change `<Kind>|<absolute path>` with Kind `Created`,
  `Changed`, `Deleted`, `Renamed` (old and new path as two lines) or `Overflow|<root>`; exits when stdin closes.
  Same lines as the C# watcher, so `src/lib/watcher.luau` keeps its parser.
- `studio <studio exe or app> <args>...`: starts Studio without showing or focusing its windows (the behaviour of
  `tests/studio/studio-hidden.ps1`), prints the process id, waits for it, exits with its code.
- `open <file> [line]`: opens a file in the user's editor (`UMBILICAL_EDITOR`, else VS Code if installed, else the
  OS default).
- `tray <name> [--test]` (item 8): shows the status icon until stdin closes. Reads one JSON line per state change on
  stdin (`{"state":"synced","project":"Subframe","port":34873,"clients":1,"revision":42,"error":null}`, states
  `waiting`, `syncing`, `synced`, `error`, and `building`, `ok` for the watch commands; optional `command`, such as
  `"build --watch"`, and `notify`, `"broken"` or `"fixed"`); prints one line per menu choice on stdout (`stop`,
  `open-folder`, `open-editor`, `copy-port`; the helper copies the port itself). Prints `ready` once the icon is
  shown, or `unavailable|<reason>` and exits 0 when there is no desktop session (SSH, a service session), so serve
  never depends on it. With `--test` there is no UI: it prints `ready`, answers each state with
  `applied|<state>|<tooltip>` (and `notify|<title>|<body>`), and takes `click|<choice>` lines as menu clicks.

## Icons and the status indicator (items 7 and 8, asked 2026-12-02)
**Item 7: every executable has its own icon, never a generic one.**
- Sources: `assets/icon.svg` is a light glyph on a transparent background, invisible on light surfaces. Add
  `assets/app-icon.svg` (the glyph on a dark rounded tile, on the macOS grid) for files and windows,
  `assets/app-icon-small.svg` (the same with solid plug halves, because the outlines blur at 16 to 24 px) and
  `assets/tray.svg` (the solid glyph in one colour) for the status icon.
- `scripts/icons.luau` rasterizes them with resvg (pinned release, sha256-checked, shared in the tools cache like
  Zig) and writes committed outputs, so normal builds need no extra tool (`--check`, part of `scripts/check.luau`,
  fails when they are stale; it also writes the review preview `build/icons-preview.{html,png}` without it):
  - `assets/generated/umbilical.ico` (16, 20, 24, 32, 40, 48, 64, 256 px, PNG entries), written by Luau; the macOS
    grid margin is mostly cropped;
  - `assets/generated/umbilical.icns` (`icp4`, `icp5`, `icp6`, `ic07` to `ic14`: 16 to 1024 px, PNG entries),
    written by Luau;
  - tray PNGs at 16/20/24/32 px for a light and a dark taskbar, and the macOS template image (18 px and @2x). The
    state marks come with item 8.
- Windows:
  - `umbilical.exe` gets the icon and a VERSIONINFO (product name "Umbilical", version, description), so Explorer,
    the taskbar and Task Manager show "Umbilical" with its icon instead of Lune's.
  - `lune build` writes its payload after the PE image, so `scripts/exe.luau` cuts the payload off, sets the
    resources (`umbilical-native resources <exe> <ico> <version>` through BeginUpdateResource), and appends the
    payload again. Lune reads its payload from the end of the file, so it must still run: tested by `--exe`.
  - `umbilical-native.exe` gets the same icon and version from a `.rc` file compiled by Zig.
- macOS:
  - A bare command-line binary has no icon in Finder or in the Dock; that is normal for a CLI and cannot survive
    Rokit's download anyway. Its visible identity is the helper.
  - The helper is extracted as a minimal app bundle, `~/Library/Caches/Umbilical/Umbilical-<hash>.app` (Info.plist
    with `LSUIElement`, `Umbilical.icns`, ad hoc signed), so the menu bar item, notifications and Activity Monitor
    show "Umbilical" with its icon. Everything stays embedded in the single `umbilical` binary.
- Check (`tests/lib/identity.luau`): the unit tests read the helper's resources (or its bundle), and
  `tests/native.luau --exe` reads the built `umbilical.exe` and the helper it extracts: the icon group holds the
  images of `umbilical.ico` and the version strings name Umbilical and the version; on macOS, `plutil`, the icns and
  `codesign --verify`. The planner shows the rendered icons at every size for review before they are accepted.

**Item 8: a status icon while Umbilical runs.**
- `umbilical serve` (and `build --watch`, `sourcemap --watch`) start `umbilical-native tray` and send it every
  state change. Windows: an icon in the notification area (Shell_NotifyIcon). macOS: a menu bar item
  (NSStatusItem, template image so it follows light and dark menu bars).
- Icon: the glyph with a state mark: none when in sync, animated or dotted while syncing, amber when waiting for
  Studio, red on a project error. Tooltip (Windows) and menu header (macOS): "Umbilical: Subframe, port 34873,
  1 Studio connected, in sync (r42)".
- Menu: Open project folder, Open in editor, Copy port, Stop server. Optional notification when the project breaks
  and when it builds again (off by default, `--notify`).
- One icon per running server. `--no-tray` and `UMBILICAL_NO_TRAY=1` turn it off; it is off in CI and over SSH,
  and a missing or crashing helper never stops serve.
- Tests: `tests/native.luau` drives `tray` in a test mode that echoes each applied state and accepts simulated menu
  clicks on stdin; `tests/serve.luau` checks that serve sends the states and obeys `stop`. Seeing the real icon
  is a manual check on Windows; on macOS it is never seen by a person (see Gates).

## Release layout (item 9, asked 2026-12-02)
The v0.3.0 release had `Umbilical.rbxm` (nothing says it is the Studio plugin), a bare `SHA256SUMS`, one zip per OS
with no explanation and generated notes listing commits. From v0.4.0 every release looks like this:

| Asset | What it is |
|---|---|
| `umbilical-<v>-windows-x86_64.zip` | `umbilical.exe` (what Rokit installs), `LICENSE`, `README.txt` |
| `umbilical-<v>-macos-aarch64.zip` | `umbilical` for Apple Silicon (experimental), `LICENSE`, `README.txt` |
| `umbilical-studio-plugin-<v>.rbxm` | the Roblox Studio plugin, for a manual install |
| `SHA256SUMS.txt` | SHA-256 of every asset above |

- Every asset gets a GitHub build provenance attestation (`actions/attest-build-provenance`), verifiable with
  `gh attestation verify <file> --repo arthurffht/umbilical`.
- Title `Umbilical <v>`. The notes are built from `docs/release-notes.md` (a committed template) and the `<v>`
  section of `CHANGELOG.md` (Keep a Changelog format). They contain:
  - one line on what the release brings;
  - a downloads table (file, who needs it);
  - install steps: the Rokit line, then `umbilical plugin install`, or a manual copy of the `.rbxm` into the plugins
    folder of each OS;
  - a platform table: Windows x64 tested (CI plus a real Roblox Studio); macOS on Apple Silicon **experimental**,
    built and tested on GitHub's macOS runners without Roblox Studio and never run on a real Mac with Studio (the
    maintainer has no Mac), with a request to report problems;
  - how to verify (checksums, attestation);
  - the changes from `CHANGELOG.md`, and a compare link to the previous tag.
- The release workflow fails before publishing when the tag differs from `VERSION` in `src/main.luau`, when
  `CHANGELOG.md` has no section for it, or when an asset is missing. `scripts/package.luau --notes` renders the
  notes locally, so a dry run (workflow_dispatch) uploads them for review.
- Rokit must keep installing it: the zips keep the names Rokit matches, and the executable stays at the top of the
  zip (checked against Rokit's source).
- Old releases (v0.1.0 to v0.3.0) are not changed without asking.

## Work items
| # | Item | Who | Status |
|---|---|---|---|
| 1 | Native helpers: Zig (Windows) and Swift (macOS) sources, `scripts/native.luau`, embedding, Windows switch | E | done (Windows & macOS non-Studio verified) |
| 2 | Platform layer and macOS: paths, Studio, plugin folder, settings, cache; CI and release matrix (windows-latest, macos-15) | E | done (Studio on Mac unverified) |
| 3 | Speed (phase 6): `tests/bench.luau`, profiling, incremental snapshot in serve | E | done (build within Lune start-up of Rojo on small projects; Adonis build still slower) |
| 4 | Plugin: port bug, bug audit, interface and design, new features, Studio tests | E | done: port fix, 7 review bugs, UI polish, pause/resume, history, errors tab, disable sync; open-in-editor left for later |
| 5 | Bug hunt over the whole code base (read only), then fixes ([phase 5 review](phase5-review.md)) | Claude Sonnet review, E fixes | done: 25 findings, all fixed with tests (batches A, plugin, B) |
| 7 | Icons: app icon, `.ico` and `.icns`, resources in `umbilical.exe` and the helper, macOS helper bundle | E (Claude Sonnet once Gemini's quota ends) | done, artwork approved |
| 8 | Status icon: notification area (Windows) and menu bar (macOS) while serve or a watch runs | E (Claude Sonnet) | done (menu and notifications not tried by a person) |
| 9 | Release layout: clear asset names, release notes from `CHANGELOG.md`, platform table (macOS experimental), checksums and provenance | E (Claude Sonnet) | done (dry run green; first tag build is v0.4.0) |
| 6 | Review, mutations, docs, release v0.4.0 (after 7 and 8) | P | done: released as v0.4.0 on 2026-12-02 |

## Gates
- Windows: `lune run scripts/check.luau --exe --studio` and `lune run tests/parity.luau --corpus --strict` green.
- macOS: the CI job on macos-15 (Apple Silicon; GitHub retired macos-14) runs the full check, parity and serve tests with the Swift helper.
- Speed: build and sourcemap equal to or faster than Rojo 7.7.1 on every corpus project (Lune's start-up of about
  47 ms documented if it keeps a small project slower); change-to-patch p95 under 100 ms on a generated 5,000-file
  project.
- Plugin: every new feature and fixed bug has a step in `tests/studio.luau` (real hidden Studio).
- Icons and status: `umbilical.exe` shows the Umbilical icon and name in Explorer and Task Manager; serve shows the
  status icon with the right state on Windows; on macOS the CI builds the bundle and the tray test mode passes.
- macOS is **experimental**. Decided (2026-12-02): the maintainer has no Mac and will not rent one. GitHub-hosted
  macOS runners (Apple Silicon) build and test everything except Roblox Studio on every push; nothing runs on a
  real Mac with Studio, and the README and every release say so.

## Results (2026-12-02)
- **Item 1, native helper.** Windows: `native/windows/main.zig`, Zig 0.17.1 (downloaded and sha256-checked by
  `scripts/native.luau`), `-O ReleaseSmall`: a 67 KB `umbilical-native.exe`, embedded in `src/generated/native.luau`
  and extracted to `%LOCALAPPDATA%\Umbilical\umbilical-native-<hash>.exe`. Measured by `tests/native.luau`: 0.73 ms
  median event latency, no idle CPU over 5 s, 5.05 MB of RAM (the C# watcher used 13 MB), 2,000 of 2,000 events in
  a burst without overflow, non-ASCII paths, file and folder renames, exit on stdin close, `studio` and `open`.
  `check.luau --exe` and `tests/studio.luau` (source and exe) green. macOS: see item 2.
- **Item 3, speed (phase 6)** (details in `docs/bench.md`):
  - `lune run scripts/check.luau --exe`: **CHECK OK** (`build/umbilical.exe` 15,038,960 bytes; includes randomized incremental-vs-full serve fuzz test in `tests/serve.luau` and `sourcemapOnly`/XML-batch/incremental unit tests in `tests/unit.luau`).
  - `lune run tests/parity.luau --exe build/umbilical.exe --corpus --strict --subframe C:\Users\arthu\Documents\Projects\subframe`: **PARITY OK** across all fixtures, Subframe, Rojo's 47 build tests, and all 8 corpus projects.
  - `tests/bench.luau --exe` (best of 3 runs, `docs/bench.md`; `build/umbilical.exe` startup ~51 ms best of 5):
    - **Sourcemap:** faster than Rojo 7.7.1 on every project (0.37x–0.72x; e.g. NevermoreEngine 1420 -> 724 ms, Adonis 750 -> 283 ms, Subframe 106 -> 70 ms, synth-5000 1886 -> 698 ms).
    - **Build:** faster than Rojo on NevermoreEngine (1334 -> 1045 ms), vmf-importer-plugin (103 -> 96 ms), rbx-bufferize (115 -> 96 ms), synth-5000 (1591 -> 1363 ms). Tiny/small projects (subframe 104 vs 109 ms, vesteria 237 vs 245 ms, rbx-util 123 vs 141 ms, iris 95 vs 108 ms, roblox-gear 81 vs 91 ms) sit within 5–18 ms of Rojo due to Lune's ~51 ms process startup. Adonis build improved from 1623 ms to 992 ms (vs Rojo 773 ms); the remaining gap is Lune's single-threaded `roblox.deserializeModel` (~650–785 ms across 76 `.rbxmx` files totaling 7.87 MB) plus `roblox.serializePlace` (~80 ms) compared to Rojo's `rayon` multi-threaded XML parsing.
    - **Serve (5,000-file synthetic project, 50 edits):** first sync 5280 -> 2708 ms (server ready 2352 ms); change-to-patch latency **min 33 ms, p50 48 ms, p95 66 ms, max 69 ms** (down from p50 4307 ms / p95 8417 ms; includes the 30 ms watcher quiet window), well under the 100 ms p95 gate.
- **Item 7, icons.** Windows: `umbilical.exe` and `umbilical-native.exe` hold `RT_ICON` 1 to 8, `RT_GROUP_ICON` 1
  and `RT_VERSION` 1 (language 1033): name and description "Umbilical", version from `src/main.luau`. Generated:
  `umbilical.ico` 20,394 bytes, `umbilical.icns` 98,422 bytes, ten tray PNGs of 324 to 721 bytes;
  `umbilical-native.exe` 94,720 bytes, `umbilical.exe` 15,323,624 bytes. `check.luau --exe` and `tests/studio.luau`
  green; CI run 46998395549 green on windows-latest and macos-15, where `icons.luau --check` reproduces the
  Windows-generated files byte for byte. Mutation: skipping the resource step of `scripts/exe.luau` fails
  `tests/native.luau --exe` ("missing PE resource directory"). Not seen by a person: Explorer and Task Manager (the
  icon and strings were read back through Windows' own APIs), and anything on a real Mac.
- **Item 8, status icon.** `native/windows/tray.zig` and `native/macos/tray.swift` (the contract above),
  `src/lib/tray.luau` (starts the helper, sends states, acts on the menu; best effort), wired into `serve` and the
  `--watch` commands. The state marks are 24 pre-rendered PNGs on Windows (`scripts/icons.luau`, 36 files in
  `--check`); macOS draws them over the template image at run time. `umbilical-native.exe` grew from 94,720 to
  178,688 bytes, `umbilical.exe` to 15,508,922 bytes. Real icon on Windows 10 (19045): `ready` after 42 ms, 0 ms of
  CPU over 10 idle seconds, 7.55 MB working set (1.62 MB private).
  - `check.luau --exe` and `tests/studio.luau` green; CI run 47011105795 green on windows-latest and macos-15, and
    the real mode printed `ready` on both runners.
  - Presence is checked from outside the helper (`tests/lib/tray_probe.ps1`): `Shell_NotifyIconGetRect` on the
    helper's hidden window, plus whether `NIM_DELETE` still finds something to delete. On Windows 10 a killed helper
    leaves a ghost that both see (the control in `tests/native.luau`); Windows Server 2025 (26100, CI) drops it by
    itself, so only the Windows 10 run proves that the helper removes its icon. Removed on stdin close, when the
    helper's parent is killed, and when a real `umbilical serve` is force-killed.
  - Found by the tests: the `--watch` commands showed their first result before the file watcher had started, so a
    change made right then was missed. The result is now shown once the watcher runs.
  - Mutation: dropping the `error` state from `serve` fails `tests/serve.luau` ("tray: a broken project is an error",
    "tray: an apply error in Studio is an error").
  - Not tried by a person: clicking the menu, the notifications, a taskbar theme change while the icon is shown, and
    anything on a real Mac (the menu bar item, its marks, the notification permission prompt).
- **Item 2, platform layer and macOS.** `src/lib/platform.luau` centralizes OS detection, cache/temp/tools dirs,
  executable suffix, Studio installs (Windows `Versions/*/RobloxStudioBeta.exe` and macOS
  `/Applications/RobloxStudio.app` then `~/Applications/RobloxStudio.app`), `ClientAppSettings.json`, content icons
  (`Contents/Resources/content` on macOS), and `studioPluginsFolder()` (`roblox.studioPluginPath()` with
  `~/Documents/Roblox/Plugins` fallback on macOS). CI (`ci.yml`, triggered on `main`, PRs, and `ci/**`) and
  `release.yml` run a matrix of `windows-latest` and `macos-15` (`macos-14` retired by GitHub).
  - `macos-15` runner results (`lune run scripts/check.luau --exe` + `scripts/package.luau`, total job 2m 32s):
    `umbilical-native` compiled with `swiftc -O -target arm64-apple-macos13` + ad-hoc `codesign` in 15,971 ms
    (**137,920 bytes / 134.7 KB**); `tests/native.luau` measured **11.77 ms** median FSEvents watch latency over 10
    samples, **2,000/2,000** burst creates without overflow, file/folder renames, nested folders, non-ASCII UTF-8
    names, stdin EOF exit, `studio` (via `/bin/sh -c "exit 7"`), and `open`; `parity` (52.1 s source, 14.2 s exe),
    `serve` (13.9 s source, 12.5 s exe), `watch`, and `mcp` all passed; `dist/umbilical-0.3.0-macos-aarch64.zip`
    packaged (**5,288,954 bytes**). Note: `lune build` appends bytecode + `cr3sc3nt` magic after Mach-O
    `__LINKEDIT`, so `codesign` rejects strict validation on `build/umbilical`, while Apple Silicon executes the
    linker-signed base binary directly (`build/umbilical version` and all 5 `--exe` suites passed).
  - Remaining unverified: real Roblox Studio on macOS (`--studio` skips cleanly when Studio is not installed).
- **Item 9, release layout.** Asset names, zip contents, the `CHANGELOG.md` reader, the notes renderer and the zip check
  are in `scripts/lib/release.luau` (tested by `tests/unit.luau`); `scripts/package.luau` builds (`dist/`), verifies
  (`--verify`), renders (`--notes <v>`) and assembles both platforms (`--assemble`). `release.yml` verifies before
  building, attests every asset (`actions/attest-build-provenance` v4.2.2) and publishes `Umbilical <v>`.
  - To release: bump `VERSION` in `src/main.luau` and `plugin/init.server.luau`, replace `Unreleased` with the date in
    that version's `CHANGELOG.md` section (and point its link at the tag), commit, push the tag `vX.Y.Z`.
  - Dry run (workflow_dispatch on `ci/release-layout`, run 46996579907, VERSION still 0.3.0):
    `umbilical-0.3.0-windows-x86_64.zip` 5,753,220 bytes, `umbilical-0.3.0-macos-aarch64.zip` 5,330,025 bytes,
    `umbilical-studio-plugin-0.3.0.rbxm` 44,876 bytes (same bytes from both builds), `SHA256SUMS.txt` 302 bytes;
    checksums OK, `gh attestation verify` passes for all four, and the artifact holds `notes.md` (0.3.0) and
    `notes-preview-0.4.0.md`. A dry run attests its files too (ref of the branch, so `--source-ref refs/tags/v<v>`
    refuses them).
  - Rokit: it picks the asset by the OS and architecture in its name (the plugin and checksum names have neither), then
    the file in the zip named after the tool (`lib/sources/extraction.rs`), so `LICENSE` and `README.txt` do not
    interfere. Checked with Rokit 1.2.0's own selection and extraction code on the dry run's files, on windows-latest
    and macos-15 (temporary workflow, run 46998210330). Not checked: `rokit install` from a published release.
  - Seen once: `tests/watch.luau` "build --watch optional external $path exits cleanly" failed on windows-latest (first
    attempt of run 46996579907), passed on the rerun and in the CI run of the same commit, and 15 of 15 times locally.
