<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/icon-dark.svg" width="84" />
  <source media="(prefers-color-scheme: light)" srcset="assets/icon-light.svg" width="84" />
  <img alt="Umbilical" src="assets/icon-dark.svg" width="84" />
</picture>

# Umbilical

**Files, tests, Studio Output, and AI agents wired straight into Roblox Studio.**

[![Release](https://img.shields.io/github/v/release/arthurffht/umbilical?style=flat-square&logo=github&label=release&color=f97316)](https://github.com/arthurffht/umbilical/releases/latest)
[![CI](https://img.shields.io/github/actions/workflow/status/arthurffht/umbilical/ci.yml?branch=main&style=flat-square&logo=githubactions&label=CI)](https://github.com/arthurffht/umbilical/actions/workflows/ci.yml)
[![Downloads](https://img.shields.io/github/downloads/arthurffht/umbilical/total?style=flat-square&color=10b981)](https://github.com/arthurffht/umbilical/releases)
[![License: MPL-2.0](https://img.shields.io/badge/license-MPL--2.0-3b82f6?style=flat-square)](LICENSE)
[![Windows 10/11](https://img.shields.io/badge/Windows-10%20%2F%2011-0ea5e9?style=flat-square)](#platform-support)
[![macOS and Linux: experimental](https://img.shields.io/badge/macOS%20%C2%B7%20Linux%20%C2%B7%20Arm-experimental-eab308?style=flat-square)](#platform-support)

[Why it exists](#why-it-exists) · [Install](#install) · [Platform support](#platform-support) · [Rojo compatibility](#rojo-compatibility) · [Daily workflow](#daily-workflow) · [Studio plugin](#studio-plugin) · [AI agents (MCP)](#ai-agents-mcp) · [How it works](#how-it-works)

</div>

---

In motorsport, the umbilical is the cable plugged into a car in the garage: firmware goes in, telemetry comes out, and checks run before the car leaves the pit lane.

Umbilical is a single executable (Windows x64; Windows on Arm, macOS and Linux are [experimental](#platform-support)) written in Luau on [Lune](https://lune-org.github.io/docs) that replaces Rojo for local Roblox Studio development. It reads any existing Rojo project (every file type, `syncRules` and references) and builds it to the same bytes as Rojo 7.7.1, keeps Studio synced across git branch switches, streams Studio Output to your terminal, runs Studio specs and Play Solo tests from the CLI, and exposes the whole thing over [MCP](https://modelcontextprotocol.io) so AI coding agents can see and verify their changes directly in Studio.

## Why it exists

If you build Roblox games from an external editor with Git and coding agents, four things slow you down every day:

1. **Sync breaks on big tree changes.** Switching git branches, deleting folders, or turning a folder into an `init.luau` module leaves stale instances or broken watchers. Umbilical re-snapshots the project (~38 ms) and diffs the full tree on every batch of saves, so branch switches are ordinary patches.
2. **You have to Alt-Tab to Studio to read Output or run a snippet.** `umbilical logs -f` tails `LogService.MessageOut` straight into your terminal with level and substring filters, and `umbilical eval` runs Luau in Edit mode without touching the Command Bar.
3. **Automated Studio testing is painful.** `umbilical test` runs Edit-mode specs and real `StudioTestService:ExecutePlayModeAsync` playtests either inside the Studio you already have open (`--open`) or in a fresh hidden Studio that never steals window focus (`--hidden`).
4. **AI agents fly blind.** With `umbilical mcp`, Claude Code, Cursor, Codex, or VS Code can wait for sync, inspect the live `DataModel`, read filtered Studio errors, run Luau in Edit mode, and execute real Play Solo checks instead of guessing.

### How it compares to Rojo

| Capability | Umbilical `v0.5.0` | Rojo `7.7.1` |
|---|---|---|
| Every Rojo file type and project feature: scripts, `.meta.json`, `.model.json`, `.json`, `.toml`, `.yaml`, `.csv`/`init.csv`, `.txt`, `.rbxm`/`.rbxmx`, `syncRules`, references (`$id`, `Rojo_Target_*`), JSONC, `globIgnorePaths` | Byte-identical `build` & `sourcemap`, checked on Rojo's 47 build tests and 8 open-source projects | Reference implementation |
| Live file sync to Roblox Studio (`serve`) | Incremental re-snapshot and tree diff (p95 75 ms on 5,000 files), every revision acknowledged | Incremental middleware watcher |
| Editor sourcemap for luau-lsp | `serve` keeps `sourcemap.json` current, no second process | Separate `rojo sourcemap --watch` |
| Model and plugin projects | `serve` mounts them under `ServerStorage`; `build --plugin --watch` for plugin development | `build --plugin`, `--watch` |
| Live `LogService.MessageOut` streaming to CLI | `umbilical logs [-f]` | — |
| Edit-mode Luau evaluation from CLI | `umbilical eval` (no `LoadStringEnabled`) | — |
| Automated open & hidden Studio test runner | `umbilical test --open` / `--hidden` | — |
| Built-in MCP server for AI coding agents | `umbilical mcp` (6 tools) | — |
| Environment health check | `umbilical doctor` | — |
| Platforms | The same six as Rojo (Windows, macOS, Linux; x64 and Arm), all but Windows x64 [experimental](#platform-support) (from 0.6.0) | Windows, macOS, Linux |
| Two-way sync (Studio → disk) | Planned ([roadmap](docs/roadmap.md), phase 8) | `rojo syncback` from a place file |
| Build and sourcemap speed | `sourcemap` faster than Rojo on all 10 benchmark projects; `build` faster on large ones, within Lune's ~51 ms start-up on small ones ([benchmarks](#benchmarks)) | Reference |

## Install

Install with [Rokit](https://github.com/rojo-rbx/rokit) on Windows, macOS or Linux (all but Windows x64 are [experimental](#platform-support)):

```bash
rokit add arthurffht/umbilical
umbilical plugin install
umbilical doctor
```

`umbilical plugin install` copies the plugin (`Umbilical.rbxm`) into Studio's local `Plugins` folder and the Dark/Light toolbar icons into Studio's `content` folder. Restart Roblox Studio once so it loads them.

### Release files

From 0.4.0, every [release](https://github.com/arthurffht/umbilical/releases/latest) holds:

| File | Who needs it |
|---|---|
| `umbilical-<version>-windows-x86_64.zip` | Windows 10/11 x64: `umbilical.exe`, `LICENSE`, `README.txt` |
| `umbilical-<version>-windows-aarch64.zip` | Windows 11 on Arm (**experimental**, from 0.6.0) |
| `umbilical-<version>-macos-aarch64.zip` | macOS on Apple Silicon (**experimental**): `umbilical`, `LICENSE`, `README.txt` |
| `umbilical-<version>-macos-x86_64.zip` | macOS on Intel (**experimental**, from 0.6.0) |
| `umbilical-<version>-linux-x86_64.zip` | Linux x64, static, any distribution (**experimental**, from 0.6.0) |
| `umbilical-<version>-linux-aarch64.zip` | Linux arm64, static, any distribution (**experimental**, from 0.6.0) |
| `umbilical-studio-plugin-<version>.rbxm` | the Roblox Studio plugin, only for a manual install |
| `SHA256SUMS.txt` | SHA-256 of the three files above |

Without Rokit, unzip the file for your system, put the executable on your `PATH` and run `umbilical plugin install`. To install only the plugin by hand, copy the `.rbxm` into the plugins folder (`%LOCALAPPDATA%\Roblox\Plugins` on Windows, `~/Documents/Roblox/Plugins` on macOS; on Linux, Studio's own folder under WSL or Wine, see [Linux](#linux)) and name it `Umbilical.rbxm`; a manual copy has no toolbar icon.

To verify a download, check it against the checksums (`sha256sum -c --ignore-missing SHA256SUMS.txt`, or `shasum -a 256 -c --ignore-missing SHA256SUMS.txt` on macOS) and its build provenance with the [GitHub CLI](https://cli.github.com):

```bash
gh attestation verify umbilical-<version>-windows-x86_64.zip --repo arthurffht/umbilical
```

Changes of every version: [CHANGELOG.md](CHANGELOG.md).

## Platform support

| Platform | Status | How it is tested |
|---|---|---|
| Windows 10/11 x64 | Tested | CI on GitHub's Windows runners, and a real Roblox Studio on the maintainer's machine. |
| Windows 11 on Arm | **Experimental** | Built and tested on GitHub's Windows Arm runners, without Roblox Studio. |
| macOS 13+ on Apple Silicon | **Experimental** | Built and tested on GitHub's macOS runners without Roblox Studio. It has never run on a real Mac with Studio. |
| macOS 13+ on Intel | **Experimental** | Built and tested on GitHub's Intel macOS runners, without Roblox Studio. |
| Linux x64 and arm64 | **Experimental** | Built and tested on GitHub's Ubuntu runners (x64 and Arm). Studio itself never tried: see [Linux](#linux). |

The maintainer has only a Windows x64 machine, so every other platform is tested by CI alone. If you try Umbilical anywhere else, please [open an issue](https://github.com/arthurffht/umbilical/issues/new) with what worked and what did not. A browser download of the macOS executable is not notarized; if macOS blocks it, run `xattr -d com.apple.quarantine umbilical`.

### Linux

Roblox Studio does not run on Linux itself, so Umbilical on Linux is the command line (`build`, `sourcemap`, `serve`, `mcp`, `doctor`, the `--watch` commands) plus the Studio you have elsewhere:

- **WSL:** run Umbilical inside WSL and Studio on Windows. `serve` listens on 127.0.0.1, which Studio should reach through WSL's localhost forwarding (not tried yet; if the plugin cannot connect, turn on WSL's mirrored networking mode). `umbilical plugin install` finds the Windows user's plugins folder. Keep the project in WSL's own file system (`~/...`): on a Windows drive (`/mnt/c/...`) inotify misses changes, so Umbilical polls, which is slower (`umbilical doctor` says which mode it uses).
- **Studio under Wine (Vinegar and similar):** `plugin install` finds the plugins folder in Vinegar's prefix (`~/.local/share/vinegar`, or the Flatpak's under `~/.var/app/org.vinegarhq.Vinegar`), `$WINEPREFIX` or `~/.wine`. Wine shares the host's network, so the plugin reaches `serve` on 127.0.0.1.
- **Dev containers and Codespaces:** run `serve` in the container and forward its port to your machine's 127.0.0.1 (VS Code does it when asked); the Studio plugin then connects as usual.
- **Anywhere:** `UMBILICAL_STUDIO_PLUGINS=<folder>` chooses the plugins folder, and `UMBILICAL_WATCH=poll` forces polling (on network drives, WSL's `/mnt` and FUSE mounts Umbilical polls by itself).

`umbilical test --hidden` needs a Studio that Umbilical can launch, so it is Windows and macOS only; on Linux, use `test --open` with the Studio you have connected. There is no status icon on Linux yet.

`umbilical doctor` verifies your entire setup in under a second:

```text
umbilical doctor (v0.5.0)
  ok   Roblox Studio: 1 install(s) found (version-7f4fdf0456f844a4)
  ok   Studio plugin: up to date (0.5.0)
  ok   Plugin icons: Dark and Light icons installed
  ok   Hidden test flags: StudioDelayRenderThrottleOnFocusLoss configured
  ok   Native helper: windows-x86_64 (%LOCALAPPDATA%\Umbilical\umbilical-native-<hash>.exe)
  ok   Project file: Subframe (default.project.json)
  ok   Live server: running on 127.0.0.1:34873 (Subframe, r4, 1 Studio client(s))
```

## Rojo compatibility

Umbilical reads Rojo projects as they are: nothing to convert. `build` and `sourcemap` produce byte-for-byte the same output as Rojo 7.7.1:

```bash
umbilical build default.project.json -o build/Dev.rbxl
umbilical sourcemap default.project.json --include-non-scripts -o sourcemap.json
umbilical serve default.project.json
```

| Supported | |
|---|---|
| Scripts | `.luau`/`.lua`, `.server`, `.client`, `.plugin`, `init.*` folders, `emitLegacyScripts` |
| Data files | `.json`/`.jsonc`, `.toml`, `.yaml`/`.yml` (as ModuleScripts), `.txt` (StringValue), `.csv` and `init.csv` (LocalizationTable) |
| Models | `.model.json`/`.model.jsonc`, `.rbxm`, `.rbxmx` (Ref properties inside them included) |
| Project features | nested projects, `$path` (also optional), `$properties`, `$attributes`, `$ignoreUnknownInstances`, `*.meta.json`, `globIgnorePaths`, `syncRules`, JSONC comments |
| References | `$id`, `id` in `.model.json` and `.meta.json`, `Rojo_Id`, `Rojo_Target_<Property>` |
| Values | every type Rojo resolves, except the few Lune 0.11 cannot write (MaterialColors, SecurityCapabilities, NetAssetRef, UniqueId, Region3int16): those stop the build with an error naming the type |

**How this is proved.** The parity gate (`lune run tests/parity.luau --corpus --strict`) builds each project with Rojo and with Umbilical and requires the same bytes for `.rbxl`/`.rbxm`, `.rbxlx`/`.rbxmx` and three sourcemap modes: Rojo's own 47 build tests, Umbilical's fixtures, and 8 open-source projects pinned by commit ([tests/corpus.json](tests/corpus.json)):

| Project | What it covers | Instances |
|---|---|---:|
| [Vesteria](https://github.com/berezaa/vesteria) | a real game, meta files | 443 |
| [RbxUtil](https://github.com/Sleitnick/RbxUtil) | Wally library monorepo, `.toml`, `.json` | 117 |
| [VMF Importer](https://github.com/MaximumADHD/Roblox-Plugins) | a Studio plugin, `.rbxmx` | 306 |
| [NevermoreEngine](https://github.com/Quenty/NevermoreEngine) | large monorepo, 660 nested projects, `globIgnorePaths` | 2,447 |
| [Iris](https://github.com/SirMallard/Iris) | UI library, nested projects, `$properties` | 72 |
| [Adonis](https://github.com/Epix-Incorporated/Adonis) | 84 `.rbxm`/`.rbxmx` assets, `.model.json` | 2,638 |
| [rbx-bufferize](https://github.com/EgoMoose/rbx-bufferize) | `syncRules` | 141 |
| [Roblox gear](https://github.com/Roblox/gear) | references (`id`, `Rojo_Target_*`) | 27 |

All 8 match Rojo exactly.

> [!NOTE]
> `umbilical serve` listens on `127.0.0.1:34873` by default (override with `--port` or `servePort` in your project file) so it never collides with an existing Rojo port if you run them side by side.

## Daily workflow

Keep `umbilical serve` running in one terminal. The Studio plugin connects automatically with no permission prompts and only syncs local places (`game.PlaceId == 0`):

```bash
# Check what Studio has synced right now (or block until the latest edit lands)
umbilical status
umbilical status --wait

# Stream Studio Output right into your terminal
umbilical logs -f
umbilical logs --level warning,error --contains wheel

# Run a quick Luau check in Edit mode (full Luau syntax, no LoadStringEnabled needed)
umbilical eval "return #workspace:GetChildren()"

# Run Edit-mode tests and Play Solo jobs in your open Studio
umbilical test --open --script tests/run.luau --playtest '{"bench":"DriveBench"}'

# Or run the same tests in an isolated hidden Studio (does not touch your open Studio)
umbilical test default.project.json --hidden --script tests/run.luau --json

# Stop a background server cleanly (safe even behind Rokit shims on Windows)
umbilical stop
```

`serve` also keeps `sourcemap.json` up to date for luau-lsp, so your editor needs no second process. Without Studio, `umbilical build -o build/Dev.rbxl --watch` rebuilds on every save, and `umbilical build --plugin MyPlugin.rbxm --watch` writes straight into Studio's local Plugins folder while you develop a plugin.

While `serve`, `build --watch` or `sourcemap --watch` runs, an Umbilical icon in the notification area (Windows) or the menu bar (macOS, experimental) shows its state: an amber mark while `serve` waits for Studio, blue while syncing or building, red when something is broken, and no mark when all is well. Its tooltip (the menu header on macOS) names the project, port, connected Studios and revision, and its menu opens the project folder or your editor, copies the port and stops the command. Add `--notify` for a notification when the project breaks and when it builds again; turn the icon off with `--no-tray` or `UMBILICAL_NO_TRAY=1`. It is never shown on CI or over SSH, and a missing or crashing icon never stops the command. Windows may put it in the hidden overflow (`^`): drag it onto the taskbar to keep it in sight.

## Studio plugin

<div align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/preview-plugin-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="assets/preview-plugin-light.png" />
    <img src="assets/preview-plugin-dark.png" alt="Umbilical Studio plugin UI in floating, diagnostics error banner, narrow sidebar, and wide bottom dock layouts" width="100%" />
  </picture>
</div>

The plugin is designed to stay out of your way and feel like a native Roblox Studio panel:

- **Native Studio Foundation look & automatic Dark/Light themes:** `BuilderSans` typography, flat 1 px hairline dividers, Properties-style `CONNECTION` rows (including a `Last sync` timestamp and apply latency), live Dark/Light Bayonet icon switching on `Studio.ThemeChanged`, and a tabbed activity pane (`Activity`, `History`, `Errors`).
- **Pause/Resume, Sync History & Error Explorer:** temporarily pause incoming patches without disconnecting (`Pause` tracks queued updates and `Resume` re-syncs cleanly), inspect the last 20 revisions in `History` with expandable touched paths, and review `Errors` (apply errors and project diagnostics with actionable hints) where clicking an item selects the target instance in Explorer.
- **Responsive across every dock shape:** vertical stack when floating or docked in a narrow 210 px sidebar (with compact icon actions), and an automatic side-by-side split (`CONNECTION` | `ACTIVITY`) when docked horizontally at the bottom next to Output.
- **Safe by default:** never syncs into Play Solo DataModels (`RunService:IsRunning()`), and in a published (cloud) place (`game.PlaceId ~= 0`) it waits until you click `Enable Sync` for that session, like Rojo's Connect button, so opening a live experience never overwrites it by itself; and lets you toggle `Disable Sync` cleanly from the panel with an inline confirmation prompt.
- **Per-place port management & isolation:** remembers the port per place, applies port edits immediately with inline validation, lets you pin a test place via `Workspace.UmbilicalPort` (with a one-click `Unpin` button and explanation banner), or disable sync on disposable places via `UmbilicalDisableSync = true`.

## AI agents (MCP)

Point any MCP client at `umbilical mcp`:

```json
{
  "mcpServers": {
    "umbilical": {
      "command": "umbilical",
      "args": ["mcp"]
    }
  }
}
```

Pass `"args": ["mcp", "--port", "34873"]` or set `UMBILICAL_PORT` if your server uses a custom port.

<details>
<summary><strong>Client setup snippets (Claude Code, Cursor, VS Code)</strong></summary>

- **Claude Code:**
  ```bash
  claude mcp add umbilical -- umbilical mcp
  ```
- **Cursor** (`.cursor/mcp.json`):
  ```json
  {
    "mcpServers": {
      "umbilical": {
        "command": "umbilical",
        "args": ["mcp"]
      }
    }
  }
  ```
- **VS Code** (`.vscode/mcp.json`):
  ```json
  {
    "servers": {
      "umbilical": {
        "type": "stdio",
        "command": "umbilical",
        "args": ["mcp"]
      }
    }
  }
  ```

</details>

| Tool | Purpose |
|---|---|
| `umbilical_status` | Sync revision, connected clients, `inSync`, apply errors, `rebuildNeeded`, warnings; supports `waitForSync: true`. |
| `umbilical_tree` | Walk the live Studio `DataModel` (`path`, `depth`, `maxNodes`, `includeProperties`, attributes, tags, script `Source`). |
| `umbilical_logs` | Read filtered Studio Output (`since` cursor, `level`, `contains`, `limit`, `clear`). |
| `umbilical_eval` | Execute Luau in Edit mode and return captured `print`/`warn` output plus serialized return values. |
| `umbilical_playtest` | Call `StudioTestService:ExecutePlayModeAsync(args)` in the open Studio and return `EndTest(result)` + playtest logs. |
| `umbilical_test` | Run Edit-mode scripts/code and sequential playtests in `open`, `hidden`, or `auto` mode. |

## How it works

```mermaid
flowchart LR
  Files["Project Files<br/>(*.luau, *.meta.json,<br/>default.project.json)"] --> Watcher["umbilical-native<br/>(Zig · Swift, 0% idle CPU)"]
  Watcher --> Serve["umbilical serve<br/>127.0.0.1:34873"]

  Serve -- "WebSocket JSON<br/>sync · patch · request" --> Plugin["Studio Plugin<br/>Apply · Bridge · Logs · UI"]
  Plugin -- "ack · logs · response" --> Serve

  Plugin <--> Studio["Roblox Studio<br/>Edit DataModel &amp;<br/>StudioTestService"]

  Agent["AI Agent"] <-- "stdio JSON-RPC 2.0" --> MCP["umbilical mcp"]
  MCP <-- "HTTP API" --> Serve
  CLI["umbilical status / logs /<br/>eval / test"] <-- "HTTP API" --> Serve
  CLI -. "--hidden RunScript CLI" .-> Studio
```

- **One binary, zero runtime dependencies.** `umbilical.exe` (or `umbilical` on macOS) bundles the Luau runtime, the Studio plugin, its Dark/Light icons and the native helper `umbilical-native` (Zig on Windows and Linux, Swift on macOS: file watching with no idle CPU and hidden Studio launches), extracted once by content hash into `%LOCALAPPDATA%\Umbilical\` (`~/Library/Caches/Umbilical/` on macOS, `~/.cache/umbilical/` on Linux).
- **Full Luau `eval` without `LoadStringEnabled`.** Snippets compile inside a temporary unparented `ModuleScript` that is immediately destroyed, giving full Luau syntax and type support in Edit mode.
- **Unthrottled hidden playtests.** `--hidden` ensures `StudioDelayRenderThrottleOnFocusLoss` is enabled in Studio's `ClientAppSettings.json`, hides every Studio window, and returns keyboard focus to whatever you were using.

<details>
<summary><strong>Full command &amp; HTTP API reference</strong></summary>

```text
umbilical build [PROJECT] (-o <FILE> | --plugin <NAME>) [--watch [--notify] [--no-tray]]
umbilical sourcemap [PROJECT] [-o <FILE>] [--include-non-scripts] [--absolute] [--watch [--notify] [--no-tray]]
umbilical serve [PROJECT] [--port <PORT>] [--sourcemap <FILE> | --no-sourcemap] [--notify] [--no-tray]
umbilical status [PROJECT] [--wait] [--port <PORT>] [--timeout <S>] [--json]
umbilical logs [PROJECT] [-f|--follow] [--level L] [--contains S] [--since N] [--limit N] [--clear] [--json]
umbilical eval <CODE> [--port <PORT>] [--timeout <S>] [--json]
umbilical test [PROJECT] [--open|--hidden|--show] [--script FILE] [--eval CODE] [--playtest JSON] [--timeout S] [--port N] [--json]
umbilical mcp [PROJECT] [--port <PORT>]
umbilical stop [PROJECT] [--port <PORT>]
umbilical doctor [PROJECT] [--port <PORT>] [--json]
umbilical plugin install
umbilical version
```

`build --plugin <NAME>` writes a `.rbxm`/`.rbxmx` model to Studio's local `Plugins` folder (combine with `--watch` for live plugin development). `serve` automatically maintains `<project>/sourcemap.json` (`--include-non-scripts` format, override with `--sourcemap` or `--no-sourcemap`) and mounts non-DataModel model projects under `ServerStorage`.

HTTP endpoints on `http://127.0.0.1:<port>` (full spec in [docs/protocol.md](docs/protocol.md)):
`GET /status` · `POST /sync/wait` · `GET /logs` · `POST /logs/clear` · `POST /tree` · `POST /eval` · `POST /playtest` · `POST /stop`

</details>

<details>
<summary><strong>Troubleshooting &amp; FAQ</strong></summary>

- **Plugin shows `Off` in a published (cloud) place:** it waits for you: click `Enable Sync` in the panel to sync your files into that place for this session (your files win over edits made in Studio). To keep a project away from the wrong places, list the allowed ones in `servePlaceIds` or the forbidden ones in `blockedPlaceIds`; the plugin then shows `Refused`.
- **Plugin shows `Refused` in Studio:** the place's id is not in the project's `servePlaceIds`, or is in its `blockedPlaceIds`.
- **Running two projects at the same time:** Give each project a different `servePort` in `default.project.json` (or `--port <N>`) and set the `Workspace` attribute `UmbilicalPort = <N>` on the local place file so each Studio window stays pinned to its own server.
- **Plugin upgraded but UI still looks old:** Run `umbilical plugin install`, check `umbilical doctor`, and restart Roblox Studio — Studio only reloads `.rbxm` plugins on startup.
- **Using `umbilical` on CI (no Roblox Studio installed):** `build`, `sourcemap`, `serve`, `mcp`, and `doctor` all work without Studio installed; `umbilical doctor` cleanly reports Studio as missing rather than crashing.

</details>

## Benchmarks

Measured on Windows 10 (i7-3770, 16 GB RAM), `umbilical.exe` 0.4.0 against Rojo 7.7.1, best of 3 runs, same output bytes (`lune run tests/bench.luau --exe`, details in [docs/bench.md](docs/bench.md)):

| Project | `build`: Rojo / Umbilical | `sourcemap --include-non-scripts`: Rojo / Umbilical |
|---|---:|---:|
| [Subframe](https://github.com/arthurffht/subframe) | 104 / 109 ms | 106 / 70 ms |
| RbxUtil | 123 / 141 ms | 126 / 76 ms |
| Vesteria | 237 / 245 ms | 234 / 107 ms |
| Iris | 95 / 108 ms | 95 / 59 ms |
| roblox-gear | 81 / 91 ms | 83 / 60 ms |
| vmf-importer-plugin | 103 / 96 ms | 89 / 60 ms |
| rbx-bufferize | 115 / 96 ms | 122 / 67 ms |
| Adonis | 773 / 992 ms | 750 / 283 ms |
| NevermoreEngine | 1,334 / 1,045 ms | 1,420 / 724 ms |
| Generated, 5,000 files | 1,591 / 1,363 ms | 1,886 / 698 ms |

`sourcemap` is faster than Rojo everywhere. `build` is faster on large projects; on small ones the gap is Lune's ~51 ms process start-up, and Adonis is bound by Lune's single-threaded XML reader (76 `.rbxmx` files, 7.9 MB) where Rojo parses in parallel.

| Live sync | Measured |
|---|---:|
| File save → live patch, 5,000-file project (includes the 30 ms debounce) | p50 57 ms, p95 75 ms |
| First sync of a 5,000-file project | 2.7 s |
| Idle footprint (`umbilical serve` + native helper) | 0% CPU, 23.5 MB RAM |
| Release archive (`umbilical-0.4.0-windows-x86_64.zip`) | 5.8 MB |

## Building from source

Requires [Rokit](https://github.com/rojo-rbx/rokit) on any of the [platforms](#platform-support), and `rokit install`:

```bash
lune run scripts/check.luau                 # format, types (CLI + plugin), unit, Rojo parity, serve, mcp
lune run scripts/check.luau --exe           # also builds build/umbilical.exe and re-runs all suites against it
lune run scripts/check.luau --exe --studio  # also runs the full end-to-end suite in a real hidden Roblox Studio
lune run scripts/check.luau --corpus        # also checks the 8 open-source projects against Rojo (first run ~3 min)
```

Roadmap to 1.0: [docs/roadmap.md](docs/roadmap.md). Phase logs and technical notes: [docs/spike.md](docs/spike.md) · [docs/phase2.md](docs/phase2.md) · [docs/phase3.md](docs/phase3.md) · [docs/phase4.md](docs/phase4.md) · [docs/phase5.md](docs/phase5.md) · [docs/protocol.md](docs/protocol.md). Changes: [CHANGELOG.md](CHANGELOG.md).

## License

Mozilla Public License 2.0 ([LICENSE](LICENSE)).
