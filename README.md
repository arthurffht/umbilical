<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/icon-dark.svg" width="80" />
  <source media="(prefers-color-scheme: light)" srcset="assets/icon-light.svg" width="80" />
  <img alt="Umbilical" src="assets/icon-dark.svg" width="80" />
</picture>

# Umbilical

**Files, tests, Studio Output, and AI agents wired straight into Roblox Studio.**

[![Release](https://img.shields.io/github/v/release/arthurffht/umbilical?style=flat-square&logo=github&label=release&color=f97316)](https://github.com/arthurffht/umbilical/releases/latest)
[![CI](https://img.shields.io/github/actions/workflow/status/arthurffht/umbilical/ci.yml?branch=main&style=flat-square&logo=githubactions&label=CI)](https://github.com/arthurffht/umbilical/actions/workflows/ci.yml)
[![License: MPL-2.0](https://img.shields.io/badge/license-MPL--2.0-3b82f6?style=flat-square)](LICENSE)
[![Windows 10/11](https://img.shields.io/badge/Windows-10%20%2F%2011-0ea5e9?style=flat-square)](https://github.com/arthurffht/umbilical/releases)

[Why it exists](#why-it-exists) · [Install](#install) · [Daily workflow](#daily-workflow) · [Studio plugin](#studio-plugin) · [AI agents (MCP)](#ai-agents-mcp) · [How it works](#how-it-works)

</div>

---

In motorsport, the umbilical is the cable plugged into a car in the garage: firmware goes in, telemetry comes out, and checks run before the car leaves the pit lane.

Umbilical is a single Windows executable written in Luau on [Lune](https://lune-org.github.io/docs) that replaces Rojo for local Roblox Studio development. It reads your existing `default.project.json`, keeps Studio synced across git branch switches, streams Studio Output to your terminal, runs Studio specs and Play Solo tests from the CLI, and exposes the whole thing over [MCP](https://modelcontextprotocol.io) so AI coding agents can actually see and verify their changes.

## Why it exists

If you develop Roblox games from an external editor with Git and coding agents, four things get in the way every day:

1. **Sync breaks on big tree changes.** Switching git branches, deleting folders, or turning a folder into an `init.luau` module leaves stale instances or broken watchers. Umbilical re-snapshots the project (~38 ms) and diffs the whole tree on every batch of saves, so branch switches are ordinary patches.
2. **You have to Alt-Tab to Studio to read Output or run a snippet.** `umbilical logs -f` tails `LogService.MessageOut` straight into your terminal with level and substring filters, and `umbilical eval` runs Luau in Edit mode without touching the Command Bar.
3. **Automated Studio testing is painful.** `umbilical test` runs Edit-mode specs and real `StudioTestService:ExecutePlayModeAsync` playtests either inside the Studio you already have open (`--open`) or in a fresh hidden Studio that never steals window focus (`--hidden`).
4. **AI agents fly blind.** With `umbilical mcp`, Claude Code, Cursor, or VS Code can wait for sync, inspect the live `DataModel`, read filtered Studio errors, run Luau in Edit mode, and execute real Play Solo checks instead of guessing.

## Install

Install with [Rokit](https://github.com/rojo-rbx/rokit):

```bash
rokit add arthurffht/umbilical
umbilical plugin install
umbilical doctor
```

Or download `umbilical-<version>-windows-x86_64.zip` from [Releases](https://github.com/arthurffht/umbilical/releases/latest), drop `umbilical.exe` on your `PATH`, and run `umbilical plugin install`. Restart Roblox Studio once so it loads `Umbilical.rbxm` and the Dark/Light Ribbon icons.

`umbilical doctor` verifies your entire setup in under a second:

```text
umbilical doctor (v0.2.0)
  ok   Roblox Studio: 1 install(s) found (version-7f4fdf0456f844a4)
  ok   Studio plugin: up to date (0.2.0, 26699 bytes)
  ok   Plugin icons: Dark and Light icons installed
  ok   Hidden test flags: StudioDelayRenderThrottleOnFocusLoss configured
  ok   File watcher (csc.exe): available
  ok   Project file: Subframe (default.project.json)
  ok   Live server: running on 127.0.0.1:34873 (Subframe, r4, 1 Studio client(s))
```

### Migrating from Rojo

Umbilical uses the same `default.project.json` format (including JSONC comments, `*.meta.json`, `globIgnorePaths`, `emitLegacyScripts`, attributes, tags, and explicit `CFrame`). Both `build` and `sourcemap` are byte-for-byte identical to Rojo 7.7.1:

```bash
umbilical build default.project.json -o build/Dev.rbxl
umbilical sourcemap default.project.json --include-non-scripts -o sourcemap.json
umbilical serve default.project.json
```

> [!NOTE]
> `umbilical serve` listens on `127.0.0.1:34873` by default (override with `--port` or `servePort` in your project file) so it never collides with an existing Rojo port if you compare them side by side.

## Daily workflow

Keep `umbilical serve` running in one terminal (the Studio plugin connects by itself with no prompts, and only touches local places where `game.PlaceId == 0`):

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

## Studio plugin

<div align="center">
  <img src="assets/preview-plugin.png" alt="Umbilical Studio plugin UI in floating, error, narrow sidebar, and wide bottom dock layouts" width="100%" />
</div>

The plugin is built to stay out of your way and look like a native Roblox Studio panel:

- Flat Studio Foundation styling (`BuilderSans` + hairline dividers) with automatic Dark and Light theme switching, including separate Dark and Light Bayonet icons on the Ribbon.
- Adapts cleanly wherever you dock it: stacked vertical layout when floating or docked in a narrow 210 px sidebar, and an automatic side-by-side split (`CONNECTION` + `ACTIVITY`) when docked horizontally at the bottom next to Output.
- Refuses published places (`game.PlaceId ~= 0`) and Play Solo DataModels (`RunService:IsRunning()`), so you never accidentally overwrite a published game.
- Pin a test place to its own port with the `Workspace` attribute `UmbilicalPort` (or disable sync on disposable places with `UmbilicalDisableSync = true`).

## AI agents (MCP)

Point any MCP-compatible client (Claude Code, Cursor, VS Code, etc.) at `umbilical mcp`:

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

Pass `"args": ["mcp", "--port", "34873"]` or set `UMBILICAL_PORT` if your server runs on a custom port.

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
  Files["Project Files<br/>(*.luau, *.meta.json,<br/>default.project.json)"] --> Watcher["C# File Watcher<br/>(0% idle CPU)"]
  Watcher --> Serve["umbilical serve<br/>127.0.0.1:34873"]

  Serve -- "WebSocket JSON<br/>sync · patch · request" --> Plugin["Studio Plugin<br/>Apply · Bridge · Logs · UI"]
  Plugin -- "ack · logs · response" --> Serve

  Plugin <--> Studio["Roblox Studio<br/>Edit DataModel &amp;<br/>StudioTestService"]

  Agent["AI Agent"] <-- "stdio JSON-RPC 2.0" --> MCP["umbilical mcp"]
  MCP <-- "HTTP API" --> Serve
  CLI["umbilical status / logs /<br/>eval / test"] <-- "HTTP API" --> Serve
  CLI -. "--hidden RunScript CLI" .-> Studio
```

- **One binary, zero runtime dependencies.** `umbilical.exe` bundles the Luau code, the Studio plugin (`Umbilical.rbxm`), both Dark/Light icons, the hidden-Studio runner, and the C# `FileSystemWatcher` source (compiled once on first run with Windows' built-in `csc.exe` into `%LOCALAPPDATA%\Umbilical\`).
- **Full Luau `eval` without `LoadStringEnabled`.** Snippets compile inside a temporary unparented `ModuleScript` that is immediately destroyed, giving full Luau syntax and type support in Edit mode.
- **Unthrottled hidden playtests.** `--hidden` ensures `StudioDelayRenderThrottleOnFocusLoss` is enabled in Studio's `ClientAppSettings.json`, hides every Studio window, and returns keyboard focus to whatever you were using.

<details>
<summary><strong>Full command &amp; HTTP API reference</strong></summary>

```text
umbilical build [PROJECT] -o <FILE>
umbilical sourcemap [PROJECT] [-o <FILE>] [--include-non-scripts] [--absolute]
umbilical serve [PROJECT] [--port <PORT>]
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

HTTP endpoints on `http://127.0.0.1:<port>` (full spec in [docs/protocol.md](docs/protocol.md)):
`GET /status` · `POST /sync/wait` · `GET /logs` · `POST /logs/clear` · `POST /tree` · `POST /eval` · `POST /playtest` · `POST /stop`

</details>

## Benchmarks

Measured on Windows 10 (i7-3770, 16 GB RAM) against [Subframe](https://github.com/arthurffht/subframe) (112 instances, 214 KB place):

| Operation | Measured |
|---|---:|
| `umbilical build` (cold exe, byte-identical to Rojo 7.7.1) | 105 ms (Rojo: 97 ms) |
| `umbilical sourcemap --include-non-scripts` | 94 ms (Rojo: 99 ms) |
| File save → live patch delivered (includes 30 ms debounce) | 47 ms median |
| Branch switch (41 files replaced at once) | 110–146 ms |
| Idle footprint (`umbilical serve` + C# watcher) | 0% CPU, 31 MB RAM |
| Release archive (`umbilical-0.2.0-windows-x86_64.zip`) | 5.6 MB |

## Building from source

Requires [Rokit](https://github.com/rojo-rbx/rokit) on Windows 10/11 (`rokit install`):

```bash
lune run scripts/check.luau                 # format, types (CLI + plugin), unit, Rojo parity, serve, mcp
lune run scripts/check.luau --exe           # also builds build/umbilical.exe and re-runs all suites against it
lune run scripts/check.luau --exe --studio  # also runs the full end-to-end suite in a real hidden Roblox Studio
```

Phase logs and technical notes: [docs/spike.md](docs/spike.md) · [docs/phase2.md](docs/phase2.md) · [docs/phase3.md](docs/phase3.md) · [docs/protocol.md](docs/protocol.md).

## License

Mozilla Public License 2.0 ([LICENSE](LICENSE)).
