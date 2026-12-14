# Changelog

All notable changes to Umbilical are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/). Before 1.0, a minor version may change behaviour.

Each section starts with a one-line summary; the release workflow builds the GitHub release notes from it (see
`docs/release-notes.md`). The entries for 0.1.0 to 0.3.0 were written after those releases, from the Git history
and the phase logs in `docs/`.

## [0.7.1] - 2026-12-13

Output files are written whole, and the repository is easier to find your way around.

### Fixed
- `build`, `build --watch`, `sourcemap`, `serve`'s `sourcemap.json` and `plugin install` wrote over the file in place,
  so Studio, luau-lsp or a script reading it during a rebuild could get half a file ("Unknown document format";
  found by the Linux arm64 runner in the 0.7.0 release). They now write `<file>.tmp` and rename it over the file;
  if the rename is refused (another program holds the file on Windows), they write in place as before.

### Changed
- Docs: an [evidence page](https://github.com/arthurffht/umbilical/blob/main/docs/evidence/README.md) with every
  measured result and the command that reproduces it; a code of conduct; engineering history moved to
  `docs/engineering/` and the protocol to `docs/reference/protocol.md`; a new README picture and social preview.

## [0.7.0] - 2026-12-13

Published places can sync without a click each session, failing tests say which check broke, and a sample game
teaches the workflow.

### Added
- **Remembered sync for published places.** The panel asks **Sync once** or **Always for this place**. A remembered
  place syncs by itself while the same project checkout serves it and nobody else changed the place since the
  last session; otherwise it asks again with the reason. **Forget place** removes it. Stored on this device only
  ([design](https://github.com/arthurffht/umbilical/blob/main/docs/engineering/pairing.md)).
- `serve`: a stable `projectId` per checkout in `welcome`, `GET /status` and `umbilical_status`; the `confirm`
  capability makes the server wait for `start` before the first sync; `welcome.roots` lists the services the project
  writes to.
- `umbilical locate`: maps an instance to its files and a file to its instances, offline (CLI and MCP).
- `examples/first-fix`: Lantern Run, a small game with a failing spec to fix.
- CONTRIBUTING.md, SECURITY.md, a shorter README, guides and references under `docs/`, and a Brazilian Portuguese
  quickstart.

### Changed
- A failing spec lists the checks that failed (up to 10) instead of `returned ok = false`.
- The plugin sends `confirm`; with a server older than 0.7 a published place asks every session, as before.

## [0.6.0] - 2026-12-08

Every platform Rojo ships (Linux, Windows on Arm and Intel Macs are experimental), a suite of Rojo's open bugs, a
four times faster `serve` for large models, and a redesigned Studio panel.

### Added
- **Linux (x64 and arm64), Windows on Arm and Intel Macs, experimental:** `umbilical-<version>-linux-x86_64.zip`,
  `linux-aarch64`, `windows-aarch64` and `macos-x86_64`, built and tested on GitHub's runners of each kind; none of
  them has run on real hardware with Studio yet. On Linux the native helper watches files with inotify, falls back
  to polling where events do not arrive (WSL's `/mnt` drives, network and FUSE file systems, the inotify watch
  limit, or `UMBILICAL_WATCH=poll`), and `plugin install` finds Studio under WSL (the Windows profile), Vinegar and
  Wine. `test --hidden` and the status icon are not available on Linux.
- `doctor` checks file watching on Linux: the method in use, WSL drives that need polling, and a low inotify limit.
- `UMBILICAL_STUDIO_PLUGINS` sets Studio's plugins folder on every platform.
- Rojo bug suite (`tests/rojobugs.luau`, part of `check`): 23 open Rojo bugs reproduced against `build` and
  `serve`, from UTF-8 byte order marks to a 10,000-instance model added while serving.
- Soak test (`tests/soak.luau`): random file churn against `serve` for as long as asked, checking after every round
  that the server answers and matches a fresh snapshot; CI runs it for an hour on every target.

### Changed
- **Studio plugin, redesigned:** the panel is styled by one StyleSheet (Roblox's UI styling: design tokens from
  Studio's theme, rules with hover and press transitions) instead of colours set from code, and StyleQuery rules
  pick its layout from its size: icon tabs in a narrow sidebar, status and details only in a short strip, details
  beside the feed when docked wide. What needs attention is one callout with one action (Enable sync, Resume,
  Retry, Details); icons come from Studio's BuilderIcons font, with tooltips; Activity, History and Errors are
  segmented tabs with counts, and only the visible one is drawn. Features and settings are unchanged; "Enable Sync"
  is now "Enable sync", and an apply quicker than a millisecond shows as "<1 ms".
- `serve` reads the properties of model files (`.rbxm`, `.rbxmx`) about four times faster: each class's defaults
  are read once, properties the protocol cannot carry are skipped, and in binary models the properties without a
  default are probed once per class. A 10,000-part model reaches the plugin in 2.7 s instead of 10.7 s; what is
  sent does not change.

### Fixed
- `.rbxmx` files that start with an XML declaration (`<?xml version="1.0"?>`), a byte order mark or a comment were
  refused as "Unknown document format"; Rojo reads them.
- JSON files (projects, `.model.json`, `.meta.json`, JSON modules) may start with a UTF-8 byte order mark
  (rojo#1307).
- `"Color3uint8": [r, g, b]` is accepted in project and model files, as Rojo's syncback writes it (rojo#1356).
- Studio plugin: a sync no longer deletes `workspace.CurrentCamera` when the project maps Workspace without it
  (rojo#981).
- Errors from a malformed model file no longer include a Lune stack trace.
- `build` writes instances of classes that Lune's reflection database does not know (a class Roblox added
  recently, say) as Rojo does, byte for byte, instead of failing with a stack trace.
- `serve` on a case-sensitive file system (Linux): renaming a file or folder by case only (`shared` to `Shared`)
  removed it from the served tree (rojo#640).
- `serve` follows linked folders (symbolic links, and junctions on Windows): edits made through the link or in the
  folder it points to are synced, also when that folder is outside the project (rojo#278, rojo#392). A folder
  linked into its own parent makes `build` and `serve` fail with one line that says so, instead of a system error
  and a stack trace; on Linux the file watcher no longer walks such a loop.
- `serve` and the `--watch` commands on Linux: a `$path` outside the project folder whose path has capital letters
  made the watcher watch an ancestor instead (as far up as `/home` for `/home/Ana/Shared`), since the watched
  folders were worked out from paths in lower case.
- On Linux, a folder with `Init.luau` (capital I) made `build` and `serve` fail with "No such file or directory":
  file names were compared without case, as on Windows and macOS. On Linux `Init.luau` is now a module named
  Init, as Rojo does there (found by the soak test on the Linux runners).
- A file system error (a file that vanishes while being read, say) names the file and no longer prints Lune's stack
  trace.

## [0.5.0] - 2026-12-08

The Studio plugin syncs published (cloud) places, as Rojo does, after you click Enable Sync.

### Changed
- Studio plugin: a published place (`game.PlaceId ~= 0`) is no longer refused. The plugin waits in `Off` until you
  click `Enable Sync`, like Rojo's Connect button, and then syncs it for the rest of the session; local places still
  connect by themselves. The project's `servePlaceIds` and `blockedPlaceIds` still decide which places a server
  accepts. In a published place, `Disable Sync` lasts for the session and writes no attribute into the place.

## [0.4.0] - 2026-12-02

macOS on Apple Silicon (experimental), native helpers, a much faster incremental `serve`, a hardened server and
plugin, and a clearer release layout.

### Added
- **macOS on Apple Silicon, experimental** (macOS 13+, arm64): `umbilical-<version>-macos-aarch64.zip`. It is built
  and tested on GitHub's macOS runners without Roblox Studio and has never run on a real Mac with Studio.
- Native helper `umbilical-native`, embedded in the executable, for file watching and launching a hidden Studio: Zig
  on Windows, Swift with FSEvents on macOS (experimental). On Windows it replaces the C# watcher compiled on first
  use with `csc.exe` and the PowerShell hidden-Studio script; it measured 0.73 ms median event latency and 5 MB of
  RAM (the C# watcher used 13 MB).
- Studio plugin: pause and resume, a history of the last 20 revisions, an errors tab that selects the failing
  instance, a Disable Sync control, and a last-sync row with the apply latency.
- Icons: the executables carry the Umbilical icon and version information on Windows; on macOS (experimental) the
  native helper is an app bundle with the icon.
- Status icon: while `serve`, `build --watch` or `sourcemap --watch` runs, an icon in the Windows notification area
  or the macOS menu bar (experimental) shows the state, with a menu to open the project folder or the editor, copy
  the port and stop the command. `--notify` announces when the project breaks and when it builds again; `--no-tray`
  or `UMBILICAL_NO_TRAY=1` turns the icon off, and it stays off on CI.
- Release layout: the plugin is `umbilical-studio-plugin-<version>.rbxm`, each zip also holds `LICENSE` and
  `README.txt`, checksums are in `SHA256SUMS.txt`, every asset has a GitHub build provenance attestation, and the
  release notes come from this file.

### Changed
- `serve` snapshots and diffs incrementally: on a generated 5,000-file project, change-to-patch latency went from
  p95 8.4 s to p95 75 ms (including the 30 ms quiet wait), and the first sync from 5.3 s to 2.7 s.
- `sourcemap` is faster than Rojo 7.7.1 on all ten benchmark projects (0.37x to 0.72x of its time). `build` is
  faster on four of them; on five small ones it is 5 to 18 ms slower (Lune starts in about 51 ms), and on Adonis it
  takes 992 ms against Rojo's 773 ms. Details in `docs/bench.md`.
- The plugin's port field applies at once, is remembered per place, and a place pinned with
  `Workspace.UmbilicalPort` says so and can be unpinned.

### Security
- `serve` rejects HTTP requests that carry an `Origin` header or a foreign `Host`, and any `POST` that is not
  `application/json`. Before this, any web page open in a browser could run Luau in the connected Studio through
  `/eval`, or stop the server.
- Known limitation: Lune 0.11.1 does not expose the headers of a WebSocket upgrade, so the same check cannot be
  applied to the plugin's WebSocket (see `docs/reference/protocol.md`).

### Fixed
A review of the whole code base produced 25 findings, all fixed (`docs/engineering/phase5-review.md`):
- `serve`: non-finite numbers reached Studio as 0; one non-UTF-8 string stopped the server; `/sync/wait`,
  `status --wait` and `test --open` succeeded with a broken project or after apply errors; a fix inside a new folder
  and an external `$path` added while serving were not watched; an optional external `$path` with a missing parent
  stopped the watcher; the plugin kept showing a project error that had been fixed; apply errors disappeared after
  the next clean sync although the change was never applied.
- Studio plugin: changing the port or pressing Reconnect never reconnected; removing and restoring a service left
  stale code; property resets on services failed; non-UTF-8 output hung `eval` and stalled the logs; `Axes`, `Faces`
  and `Ray` values could not sync; patches could interleave; the wide layout could lose its divider.
- CLI: `test --open` without a project ignored `servePort`; `test` could run against another project served on the
  same port; a mistyped project path fell back to the default port; warnings went to standard output and corrupted
  `sourcemap` and MCP output; an unreadable `ClientAppSettings.json` was overwritten.
- Parsing: a byte order mark broke CSV and TOML files; some YAML sequences, multiline scalars and tags differed from
  Rojo; UNC paths were corrupted.
- Also fixed during the phase: the incremental `serve` left an old path in `sourcemap.json` when a script became a
  folder module (`foo.luau` -> `foo/init.luau`); `build --watch` and `sourcemap --watch` could miss a change made
  right after their first result, before the file watcher had started.

## [0.3.0] - 2026-12-02

Every Rojo project: all file types, `syncRules` and references, built to the same bytes as Rojo 7.7.1. Windows only.

### Added
- File types `.json`, `.jsonc`, `.toml`, `.yaml`, `.yml`, `.csv` and `init.csv`, `.model.json` and `.model.jsonc`,
  and `.rbxm` and `.rbxmx` inside the project tree.
- Project features `syncRules` and references (`$id`, `id` in model and meta files, `Rojo_Id`,
  `Rojo_Target_<Property>`), and the remaining value types that Lune 0.11 can write.
- `build --watch`, `build --plugin <name>` and `sourcemap --watch`.
- `serve` keeps `sourcemap.json` up to date (`--sourcemap`, `--no-sourcemap`) and serves model and plugin projects,
  mounted under `ServerStorage`.
- Parity gate over Rojo's 47 build tests and 8 open-source projects pinned by commit.

### Fixed
- Explicit `Float32` and `Int32` attributes are written with their own types, as Rojo does.
- A nested project with an empty tree makes no instance, as in Rojo.
- `serve` drops clients that disconnected, so status and Studio requests no longer pick a closed connection.

### Known limitations
- `MaterialColors`, `SecurityCapabilities`, `NetAssetRef`, `UniqueId`, `Region3` and `Region3int16` values cannot be
  written with Lune 0.11; the build stops with an error naming the type.
- `build` and `sourcemap` took up to about 2 times Rojo's time on large projects.

## [0.2.0] - 2026-12-02

Tests in Roblox Studio, an MCP server for AI agents, Studio Output in the terminal, and a redesigned plugin.
Windows only.

### Added
- `umbilical test`: Edit-mode scripts and Play Solo tests in the open Studio (`--open`) or in a hidden Studio
  (`--hidden`), with a JSON report.
- `umbilical mcp`: an MCP server over stdio with tools for status, the live instance tree, logs, evaluation,
  playtests and tests.
- Live streaming of Studio Output to the server, and Luau evaluation in Edit mode.
- `umbilical status`, `logs`, `eval`, `stop` and `doctor`.

### Changed
- Redesigned Studio plugin panel that follows Studio's dark and light themes, with an activity list and a new
  toolbar icon that `plugin install` copies into Studio.

## [0.1.1] - 2026-12-01

A sync fix found while moving the first real game to Umbilical. Windows only.

### Fixed
- Properties that a plugin cannot set (`NotScriptable`, such as `Workspace.UseFixedSimulation`) are no longer sent
  to Studio, where every sync reported them as errors. `serve` reports a change to one of them as needing a rebuild.

## [0.1.0] - 2026-12-01

First release: `build`, `sourcemap` and live `serve` for Rojo-style projects, with a Studio plugin. Windows only.

### Added
- `umbilical build` (`.rbxl`, `.rbxlx`, `.rbxm`, `.rbxmx`) and `umbilical sourcemap`, with the same bytes as Rojo
  7.7.1 for the supported subset: scripts, `.txt`, meta files, nested projects, properties and attributes.
- `umbilical serve`: live sync into Studio over a WebSocket, every revision acknowledged, with `/status` and `/stop`.
- Studio plugin and `umbilical plugin install`.
- One Windows x64 executable (`umbilical-0.1.0-windows-x86_64.zip`), installable with Rokit.

[0.6.0]: https://github.com/arthurffht/umbilical/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/arthurffht/umbilical/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/arthurffht/umbilical/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/arthurffht/umbilical/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/arthurffht/umbilical/compare/v0.1.1...v0.2.0
[0.1.1]: https://github.com/arthurffht/umbilical/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/arthurffht/umbilical/releases/tag/v0.1.0
