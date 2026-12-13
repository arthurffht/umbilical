<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/readme/hero-dark.png" />
  <source media="(prefers-color-scheme: light)" srcset="assets/readme/hero-light.png" />
  <img alt="Umbilical: your files, live in Roblox Studio. The Umbilical panel in Studio beside a terminal running umbilical serve." src="assets/readme/hero-dark.png" width="100%" />
</picture>

[![Release](https://img.shields.io/github/v/release/arthurffht/umbilical?style=flat-square&logo=github&label=release&color=f97316)](https://github.com/arthurffht/umbilical/releases/latest)
[![CI](https://img.shields.io/github/actions/workflow/status/arthurffht/umbilical/ci.yml?branch=main&style=flat-square&logo=githubactions&label=CI)](https://github.com/arthurffht/umbilical/actions/workflows/ci.yml)
[![Downloads](https://img.shields.io/github/downloads/arthurffht/umbilical/total?style=flat-square&color=10b981)](https://github.com/arthurffht/umbilical/releases)
[![License: MPL-2.0](https://img.shields.io/badge/license-MPL--2.0-3b82f6?style=flat-square)](LICENSE)
[![Windows 10/11](https://img.shields.io/badge/Windows-10%20%2F%2011-0ea5e9?style=flat-square)](#platform-support)
[![macOS and Linux: experimental](https://img.shields.io/badge/macOS%20%C2%B7%20Linux%20%C2%B7%20Arm-experimental-eab308?style=flat-square)](#platform-support)

[Install](#install) · [How it works](#how-it-works) · [Studio panel](#the-studio-panel) · [Daily workflow](#daily-workflow) · [AI agents](#ai-agents-mcp) · [Rojo compatibility](#rojo-compatibility) · [Platforms](#platform-support) · [Benchmarks](#benchmarks)

</div>

---

In motorsport, the umbilical is the cable plugged into a car in the garage: firmware goes in, telemetry comes out, and checks run before the car leaves the pit lane.

Umbilical is that cable for Roblox Studio. One executable, written in Luau on [Lune](https://lune-org.github.io/docs), that replaces Rojo for local development: it reads any Rojo project as it is and builds it to the same bytes as Rojo 7.7.1, keeps Studio in sync across git branch switches, streams Studio Output to your terminal, runs Studio specs and Play Solo tests from the command line, and gives AI coding agents the same view over [MCP](https://modelcontextprotocol.io).

## Why it exists

<table>
<tr>
<td width="50%" valign="top">

**Sync that survives git**<br/>
Switching branches, deleting folders or turning a folder into an `init.luau` module leaves Rojo with stale instances. Umbilical re-snapshots the project (~38 ms) and diffs the whole tree on every batch of saves, so a branch switch is an ordinary patch.

</td>
<td width="50%" valign="top">

**Studio Output in your terminal**<br/>
`umbilical logs -f` follows `LogService.MessageOut` with level and text filters, and `umbilical eval` runs Luau in Edit mode: no Alt-Tab, no Command Bar.

</td>
</tr>
<tr>
<td valign="top">

**Tests from the command line**<br/>
`umbilical test` runs Edit-mode specs and real `StudioTestService` playtests in the Studio you have open (`--open`) or in a hidden one that never takes your window focus (`--hidden`).

</td>
<td valign="top">

**AI agents that can see Studio**<br/>
With `umbilical mcp`, Claude Code, Cursor, Codex or VS Code wait for the sync, read the live `DataModel` and Studio's errors, run Luau and play tests, instead of guessing.

</td>
</tr>
</table>

## Install

With [Rokit](https://github.com/rojo-rbx/rokit), on Windows, macOS or Linux (all but Windows x64 are [experimental](#platform-support)):

```bash
rokit add arthurffht/umbilical
umbilical plugin install   # the Studio plugin and its icons; restart Studio once
umbilical doctor           # checks the whole setup in under a second
```

```text
umbilical doctor (v0.6.0)
  ok   Roblox Studio: 1 install(s) found (version-7f4fdf0456f844a4)
  ok   Studio plugin: up to date (0.6.0)
  ok   Plugin icons: Dark and Light icons installed
  ok   Hidden test flags: StudioDelayRenderThrottleOnFocusLoss configured
  ok   Native helper: windows-x86_64 (%LOCALAPPDATA%\Umbilical\umbilical-native-<hash>.exe)
  ok   Project file: Subframe (default.project.json)
  ok   Live server: running on 127.0.0.1:34873 (Subframe, r4, 1 Studio client(s))
```

Then, in your project folder, `umbilical serve`. The plugin connects by itself.

<details>
<summary><strong>Release files, manual install and verification</strong></summary>

<br/>

Every [release](https://github.com/arthurffht/umbilical/releases/latest) holds:

| File | Who needs it |
|---|---|
| `umbilical-<version>-windows-x86_64.zip` | Windows 10/11 x64: `umbilical.exe`, `LICENSE`, `README.txt` |
| `umbilical-<version>-windows-aarch64.zip` | Windows 11 on Arm (**experimental**, from 0.6.0) |
| `umbilical-<version>-macos-aarch64.zip` | macOS on Apple Silicon (**experimental**) |
| `umbilical-<version>-macos-x86_64.zip` | macOS on Intel (**experimental**, from 0.6.0) |
| `umbilical-<version>-linux-x86_64.zip` | Linux x64, static, any distribution (**experimental**, from 0.6.0) |
| `umbilical-<version>-linux-aarch64.zip` | Linux arm64, static, any distribution (**experimental**, from 0.6.0) |
| `umbilical-studio-plugin-<version>.rbxm` | the Roblox Studio plugin, only for a manual install |
| `SHA256SUMS.txt` | SHA-256 of every file above |

Without Rokit, unzip the file for your system, put the executable on your `PATH` and run `umbilical plugin install`. To install only the plugin by hand, copy the `.rbxm` into Studio's plugins folder (`%LOCALAPPDATA%\Roblox\Plugins` on Windows, `~/Documents/Roblox/Plugins` on macOS; on Linux, Studio's own folder under WSL or Wine, see [Linux](#linux)) as `Umbilical.rbxm`; a manual copy has no toolbar icon.

To verify a download, check it against the checksums (`sha256sum -c --ignore-missing SHA256SUMS.txt`, or `shasum -a 256 -c --ignore-missing SHA256SUMS.txt` on macOS) and its build provenance with the [GitHub CLI](https://cli.github.com):

```bash
gh attestation verify umbilical-<version>-windows-x86_64.zip --repo arthurffht/umbilical
```

Changes of every version: [CHANGELOG.md](CHANGELOG.md).

</details>

## How it works

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/readme/flow-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="assets/readme/flow-light.svg" />
  <img alt="Your project's files go to umbilical serve, which patches Roblox Studio through the Umbilical plugin and gets acknowledgements and logs back. AI agents reach the server through umbilical mcp, the terminal through HTTP, and umbilical test --hidden starts a hidden Studio." src="assets/readme/flow-dark.svg" width="100%" />
</picture>

- **One process watches, one cable syncs.** `umbilical serve` watches your files with the native helper `umbilical-native` (Zig on Windows and Linux, Swift on macOS: no CPU while idle), re-snapshots what changed, diffs the tree and sends the plugin a patch over a WebSocket on `127.0.0.1`. The plugin acknowledges every revision, so `umbilical status --wait` and your agents know when Studio has your last save.
- **One binary, nothing else to install.** `umbilical.exe` (or `umbilical`) bundles the Luau runtime, the Studio plugin, its icons and the native helper, extracted once by content hash into `%LOCALAPPDATA%\Umbilical\` (`~/Library/Caches/Umbilical/` on macOS, `~/.cache/umbilical/` on Linux).
- **Full Luau `eval` without `LoadStringEnabled`.** Snippets compile inside a temporary, unparented `ModuleScript` that is destroyed right after.
- **Hidden tests at full speed.** `--hidden` sets `StudioDelayRenderThrottleOnFocusLoss` in Studio's `ClientAppSettings.json`, hides every window of that Studio and gives the keyboard focus back to what you were using.

## The Studio panel

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/readme/plugin-dark.png" />
  <source media="(prefers-color-scheme: light)" srcset="assets/readme/plugin-light.png" />
  <img alt="The Umbilical panel at four sizes: a narrow sidebar showing an apply error, a floating panel with live activity, a short strip while sync is paused, and a wide bottom dock with the history of each revision." src="assets/readme/plugin-dark.png" width="100%" />
</picture>

- **Status first.** The header names the project and its state (`In sync · r42`, `Paused · 2 pending`, `Sync error`); pause, resume and reconnect sit beside it.
- **One callout, one action.** What needs you appears under the header with the one button that fixes it: `Enable sync` in a published place, `Resume` while paused, `Retry` when no server answers, `Details` for errors.
- **Fits where you dock it.** Below 250 px wide the tabs turn into icons and timestamps go; below 300 px tall only the status and details stay; from 520 px wide the details sit beside the feed.
- **Activity, History, Errors.** Every sync with its time; the last 20 revisions with their changed paths; apply and project errors, where a click selects the instance in the Explorer.
- **Studio's look, Studio's theme.** BuilderSans text, BuilderIcons glyphs with tooltips, and colours worked out from your Dark or Light theme as it changes.
- **Safe by default.** It never syncs into a running playtest, and in a published (cloud) place it waits for `Enable sync`, so opening a live experience never overwrites it. The port is kept per place; the Workspace attribute `UmbilicalPort` pins a place to a server and `UmbilicalDisableSync = true` keeps one out.
- **Built with Roblox's UI styling.** One `StyleSheet` of design tokens and rules (hover and press transitions included) instead of colours set from code, `StyleQuery` for the layouts, and redraws batched to the tab you are looking at.

## Daily workflow

Keep `umbilical serve` running in one terminal. The plugin connects with no permission prompt; in a published place it waits until you click `Enable sync`.

```bash
# What has Studio applied? (--wait blocks until your last save is in)
umbilical status
umbilical status --wait

# Studio Output in your terminal
umbilical logs -f
umbilical logs --level warning,error --contains wheel

# Luau in Edit mode (full syntax, no LoadStringEnabled)
umbilical eval "return #workspace:GetChildren()"

# Edit-mode tests and Play Solo jobs in the Studio you have open
umbilical test --open --script tests/run.luau --playtest '{"bench":"DriveBench"}'

# The same tests in a hidden Studio that leaves yours alone
umbilical test default.project.json --hidden --script tests/run.luau --json

# Stop a background server (safe behind Rokit's shims on Windows)
umbilical stop
```

`serve` also keeps `sourcemap.json` current for luau-lsp, so your editor needs no second process. Without Studio, `umbilical build -o build/Dev.rbxl --watch` rebuilds on every save, and `umbilical build --plugin MyPlugin.rbxm --watch` writes into Studio's Plugins folder while you work on a plugin.

While `serve`, `build --watch` or `sourcemap --watch` runs, an Umbilical icon in the notification area (Windows) or the menu bar (macOS, experimental) shows its state: an amber mark while `serve` waits for Studio, blue while syncing or building, red when something is broken, no mark when all is well. Its tooltip names the project, port, connected Studios and revision; its menu opens the project folder or your editor, copies the port and stops the command. Add `--notify` for a notification when the project breaks and when it builds again, or turn the icon off with `--no-tray` or `UMBILICAL_NO_TRAY=1`. It is never shown on CI or over SSH, and a missing icon never stops the command.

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

Add `"--port", "34873"` to `args`, or set `UMBILICAL_PORT`, if your server uses another port.

<details>
<summary><strong>Setup for Claude Code, Cursor and VS Code</strong></summary>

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

| Tool | What it does |
|---|---|
| `umbilical_status` | Revision, connected Studios, `inSync`, apply errors, `rebuildNeeded`, warnings; `waitForSync: true` waits for the last save. |
| `umbilical_locate` | Maps an instance to its source files or a file to its instances on disk. Works without Studio or `serve`. |
| `umbilical_tree` | Walks the live `DataModel` (`path`, `depth`, `maxNodes`, `includeProperties`, attributes, tags, script `Source`). |
| `umbilical_logs` | Studio Output, filtered (`since` cursor, `level`, `contains`, `limit`, `clear`). |
| `umbilical_eval` | Runs Luau in Edit mode; returns what it printed and its serialized return values. |
| `umbilical_playtest` | Calls `StudioTestService:ExecutePlayModeAsync(args)` in the open Studio; returns `EndTest(result)` and the playtest's logs. |
| `umbilical_test` | Edit-mode scripts and playtests in turn, `open`, `hidden` or `auto`. |

### Find the source of a Studio error

Given a stack frame in `ServerScriptService.Server`, ask `umbilical_locate` for
`{"instance":"ServerScriptService.Server"}`. To check what a change affects, pass
`{"file":"src/server/init.server.luau"}` instead. Try both directions from this checkout:

```bash
umbilical locate tests/fixtures/full --instance ServerScriptService.Server --json
umbilical locate tests/fixtures/full --file src/server/init.server.luau
```

Use the exact dotted path below the project root and file paths relative to the project folder.
Each query reads the current project from disk. The result includes all matches, even when names
collide. An instance declared inline can have no direct files. Runtime clones and unsaved Studio
changes only appear in the live tree.

## Rojo compatibility

Umbilical reads Rojo projects as they are, with nothing to convert, and `build` and `sourcemap` write byte for byte what Rojo 7.7.1 writes:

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

**How this is proved.** The parity gate (`lune run tests/parity.luau --corpus --strict`) builds each project with Rojo and with Umbilical and requires the same bytes for `.rbxl`/`.rbxm`, `.rbxlx`/`.rbxmx` and three sourcemap modes, over Rojo's own 47 build tests, Umbilical's fixtures and 8 open-source projects pinned by commit ([tests/corpus.json](tests/corpus.json)). All 8 match:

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

**Rojo's open bugs.** [`tests/rojobugs.luau`](tests/rojobugs.luau) reproduces 23 bugs still open in Rojo 7.7.1 against `build` and `serve`, from byte order marks in JSON to a 10,000-part model added while serving, linked folders and case-only renames on Linux. Every case passes but one, rojo#1336 in `serve`, which needs the two-way work of [phase 9](docs/roadmap.md). The list is in [docs/phase6.md](docs/phase6.md#rojo-bug-suite-testsrojobugsluau).

### Compared with Rojo

| | Umbilical | Rojo 7.7.1 |
|---|---|---|
| Every Rojo file type and project feature | Byte-identical `build` and `sourcemap`, checked on Rojo's 47 build tests and 8 open-source projects | Reference implementation |
| Live sync to Studio (`serve`) | Incremental re-snapshot and tree diff (p95 75 ms on 5,000 files), every revision acknowledged | Incremental middleware watcher |
| Sourcemap for luau-lsp | `serve` keeps `sourcemap.json` current, no second process | Separate `rojo sourcemap --watch` |
| Model and plugin projects | `serve` mounts them under `ServerStorage`; `build --plugin --watch` for plugin work | `build --plugin`, `--watch` |
| Studio Output in the terminal | `umbilical logs [-f]` | — |
| Luau in Edit mode from the terminal | `umbilical eval` (no `LoadStringEnabled`) | — |
| Studio tests from the terminal | `umbilical test --open` / `--hidden` | — |
| MCP server for AI agents | `umbilical mcp` (7 tools) | — |
| Setup check | `umbilical doctor` | — |
| Platforms | The same six as Rojo (Windows, macOS, Linux; x64 and Arm), all but Windows x64 [experimental](#platform-support) (from 0.6.0) | Windows, macOS, Linux |
| Two-way sync (Studio to files) | Planned ([roadmap](docs/roadmap.md), phase 9) | `rojo syncback` from a place file |
| Build and sourcemap speed | `sourcemap` faster on all 10 benchmark projects; `build` faster on large ones, within Lune's ~51 ms start-up on small ones ([benchmarks](#benchmarks)) | Reference |

> [!NOTE]
> `umbilical serve` listens on `127.0.0.1:34873` by default (change it with `--port` or `servePort` in the project file), so it never collides with a Rojo server running beside it.

## Platform support

| Platform | Status | How it is tested |
|---|---|---|
| Windows 10/11 x64 | Tested | CI on GitHub's Windows runners, and a real Roblox Studio on the maintainer's machine. |
| Windows 11 on Arm | **Experimental** | Built and tested on GitHub's Windows Arm runners, without Roblox Studio. |
| macOS 13+ on Apple Silicon | **Experimental** | Built and tested on GitHub's macOS runners, without Roblox Studio. It has never run on a real Mac with Studio. |
| macOS 13+ on Intel | **Experimental** | Built and tested on GitHub's Intel macOS runners, without Roblox Studio. |
| Linux x64 and arm64 | **Experimental** | Built and tested on GitHub's Ubuntu runners (x64 and Arm). Studio itself never tried: see [Linux](#linux). |

Every target also ran an hour of random file churn against `serve` with no crash ([soak test](docs/phase6.md#soak-testssoakluau-githubworkflowssoakyml)). The maintainer has only a Windows x64 machine, so every other platform is tested by CI alone: if you try Umbilical anywhere else, please [open an issue](https://github.com/arthurffht/umbilical/issues/new) with what worked and what did not. A browser download of the macOS executable is not notarized; if macOS blocks it, run `xattr -d com.apple.quarantine umbilical`.

### Linux

Roblox Studio does not run on Linux itself, so Umbilical on Linux is the command line (`build`, `sourcemap`, `serve`, `mcp`, `doctor`, the `--watch` commands) plus the Studio you have elsewhere:

- **WSL:** run Umbilical inside WSL and Studio on Windows. `serve` listens on 127.0.0.1, which Studio should reach through WSL's localhost forwarding (not tried yet; if the plugin cannot connect, turn on WSL's mirrored networking mode). `umbilical plugin install` finds the Windows user's plugins folder. Keep the project in WSL's own file system (`~/...`): on a Windows drive (`/mnt/c/...`) inotify misses changes, so Umbilical polls, which is slower (`umbilical doctor` says which mode it uses).
- **Studio under Wine (Vinegar and similar):** `plugin install` finds the plugins folder in Vinegar's prefix (`~/.local/share/vinegar`, or the Flatpak's under `~/.var/app/org.vinegarhq.Vinegar`), `$WINEPREFIX` or `~/.wine`. Wine shares the host's network, so the plugin reaches `serve` on 127.0.0.1.
- **Dev containers and Codespaces:** run `serve` in the container and forward its port to your machine's 127.0.0.1 (VS Code does it when asked); the plugin then connects as usual.
- **Anywhere:** `UMBILICAL_STUDIO_PLUGINS=<folder>` chooses the plugins folder, and `UMBILICAL_WATCH=poll` forces polling (on network drives, WSL's `/mnt` and FUSE mounts Umbilical polls by itself).

`umbilical test --hidden` needs a Studio that Umbilical can start, so it is Windows and macOS only; on Linux, use `test --open` with the Studio you have connected. There is no status icon on Linux yet.

## Benchmarks

Windows 10 (i7-3770, 16 GB RAM), `umbilical.exe` 0.4.0 against Rojo 7.7.1, best of 3 runs, same output bytes (`lune run tests/bench.luau --exe`, details in [docs/bench.md](docs/bench.md)):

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

`sourcemap` is faster than Rojo everywhere. `build` is faster on large projects; on small ones the gap is Lune's ~51 ms process start-up, and Adonis is bound by Lune's single-threaded XML reader (76 `.rbxmx` files, 7.9 MB) where Rojo parses in parallel. On a 50,000-instance project (0.6.0, measured once by hand), `build` took 14.3 to 15.4 s against Rojo's 18.3 s.

| Live sync | Measured |
|---|---:|
| File save → live patch, 5,000-file project (includes the 30 ms debounce) | p50 57 ms, p95 75 ms |
| First sync of a 5,000-file project | 2.7 s |
| A 10,000-part model added while serving (0.6.0) | 2.7 s (10.7 s in 0.5.0) |
| Idle footprint (`umbilical serve` + native helper) | 0% CPU, 23.5 MB RAM |
| Release archive (`umbilical-0.4.0-windows-x86_64.zip`) | 5.8 MB |

## Reference

<details>
<summary><strong>Every command and the HTTP API</strong></summary>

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

`build --plugin <NAME>` writes a `.rbxm`/`.rbxmx` model to Studio's local `Plugins` folder (with `--watch` for live plugin development). `serve` keeps `<project>/sourcemap.json` current (`--include-non-scripts` format; change it with `--sourcemap` or `--no-sourcemap`) and mounts model projects under `ServerStorage`.

HTTP endpoints on `http://127.0.0.1:<port>` (full spec in [docs/protocol.md](docs/protocol.md)):
`GET /status` · `POST /sync/wait` · `GET /logs` · `POST /logs/clear` · `POST /tree` · `POST /eval` · `POST /playtest` · `POST /stop`

</details>

<details>
<summary><strong>Troubleshooting and FAQ</strong></summary>

- **The panel says `Sync off` in a published (cloud) place:** it waits for you. Click `Enable sync` to sync your files into that place for this session (your files win over edits made in Studio). To keep a project away from the wrong places, list the allowed ones in `servePlaceIds` or the forbidden ones in `blockedPlaceIds`; the panel then says `Refused by server`.
- **The panel says `Refused by server`:** the place's id is not in the project's `servePlaceIds`, or it is in its `blockedPlaceIds`.
- **Two projects at once:** give each a different `servePort` in `default.project.json` (or `--port <N>`), and set the Workspace attribute `UmbilicalPort = <N>` in each place so every Studio stays with its own server.
- **The plugin was upgraded but looks old:** run `umbilical plugin install`, check `umbilical doctor` and restart Roblox Studio: Studio loads `.rbxm` plugins only when it starts.
- **On CI, without Roblox Studio:** `build`, `sourcemap`, `serve`, `mcp` and `doctor` work without Studio; `doctor` reports Studio as missing instead of failing.

</details>

## Building from source

Requires [Rokit](https://github.com/rojo-rbx/rokit) on any of the [platforms](#platform-support), then `rokit install`:

```bash
lune run scripts/check.luau                 # format, types (CLI + plugin), unit, Rojo parity, serve, mcp, Rojo bugs
lune run scripts/check.luau --exe           # also builds build/umbilical.exe and runs every suite against it
lune run scripts/check.luau --exe --studio  # also runs the end-to-end suite in a real hidden Roblox Studio
lune run scripts/check.luau --corpus        # also checks the 8 open-source projects against Rojo (first run ~3 min)
```

The README's pictures are generated: `lune run scripts/screenshots.luau` captures the panel in a Studio it starts off screen (Windows; your own Studio is left alone), and `lune run scripts/readme-art.luau` draws the diagram and renders the banners with a headless Chrome or Edge.

Roadmap to 1.0: [docs/roadmap.md](docs/roadmap.md). Phase logs and technical notes: [docs/spike.md](docs/spike.md) · [docs/phase2.md](docs/phase2.md) · [docs/phase3.md](docs/phase3.md) · [docs/phase4.md](docs/phase4.md) · [docs/phase5.md](docs/phase5.md) · [docs/phase6.md](docs/phase6.md) · [docs/protocol.md](docs/protocol.md). Changes: [CHANGELOG.md](CHANGELOG.md).

## License

Mozilla Public License 2.0 ([LICENSE](LICENSE)).
