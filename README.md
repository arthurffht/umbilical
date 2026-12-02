<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/icon-dark.svg" width="84" />
  <source media="(prefers-color-scheme: light)" srcset="assets/icon-light.svg" width="84" />
  <img alt="Umbilical icon" src="assets/icon-dark.svg" width="84" />
</picture>

# Umbilical

**Build, live-sync, autonomous Studio tests, and an MCP bridge for AI agents — in one standalone Windows executable.**

[![Release](https://img.shields.io/github/v/release/arthurffht/umbilical?style=flat-square&logo=github&label=release&color=f97316)](https://github.com/arthurffht/umbilical/releases/latest)
[![CI](https://img.shields.io/github/actions/workflow/status/arthurffht/umbilical/ci.yml?branch=main&style=flat-square&logo=githubactions&label=CI)](https://github.com/arthurffht/umbilical/actions/workflows/ci.yml)
[![License: MPL-2.0](https://img.shields.io/badge/license-MPL--2.0-3b82f6?style=flat-square)](LICENSE)
[![Platform: Windows](https://img.shields.io/badge/platform-Windows%2010%20%2F%2011-0ea5e9?style=flat-square&logo=windows)](https://github.com/arthurffht/umbilical/releases)
[![Built with Luau + Lune](https://img.shields.io/badge/written%20in-Luau%20%2B%20Lune-22c55e?style=flat-square)](https://lune-org.github.io/docs)

[Quick Start](#quick-start) · [Studio Plugin](#studio-plugin) · [How It Works](#how-it-works) · [Commands](#command-reference) · [MCP for AI Agents](#mcp-for-ai-agents) · [Benchmarks](#benchmarks)

</div>

---

In motorsport, the **umbilical** is the quick-disconnect cable that links a car in the garage to the engineering laptops: new software goes in, live telemetry comes out, and automated checks run before the car hits the track.

**Umbilical** does the same between your local filesystem, your AI coding agents, and **Roblox Studio**. Written in strict Luau on [Lune](https://lune-org.github.io/docs), it is a drop-in Rojo-compatible replacement (`default.project.json`) with built-in Studio testing, live Output streaming, and a native [Model Context Protocol (MCP)](https://modelcontextprotocol.io) server.

## Highlights

| Capability | What Umbilical gives you |
|---|---|
| **Byte-identical builds & sourcemaps** | `umbilical build` and `umbilical sourcemap` match Rojo 7.7.1 byte-for-byte on `.rbxl`, `.rbxm`, and `sourcemap.json`. |
| **Branch-switch proof live sync** | `umbilical serve` snapshots and diffs the full tree over a local WebSocket. Git checkouts, renames, and deleted folders are ordinary patches — no stale state or broken watchers. |
| **Autonomous Studio tests** | `umbilical test` runs Edit-mode specs and real Play Solo tests (`StudioTestService:ExecutePlayModeAsync`) in either **the Studio you already have open** (`--open`) or a **fresh hidden Studio** (`--hidden`). |
| **Built-in MCP bridge** | `umbilical mcp` lets Claude Code, Cursor, VS Code, or any MCP client inspect the live Studio tree, stream filtered Output logs, evaluate Luau in Edit mode, and run playtests. |
| **Native Studio plugin UI** | Clean, theme-aware (Dark & Light) DockWidget that adapts automatically to floating windows, narrow sidebars, and wide bottom docks — zero confirmation prompts, local places only. |
| **Single executable** | Ships as one Windows `.exe` with the C# file watcher, hidden-Studio runner, Studio plugin `.rbxm`, and Dark/Light icons embedded inside. |

---

## Studio Plugin

<div align="center">
  <img src="assets/preview-plugin.png" alt="Umbilical Studio plugin UI across floating, error banner, narrow sidebar, and wide bottom dock layouts" width="100%" />
</div>

- **Connects automatically** to `ws://127.0.0.1:34873` (or your project's `servePort`) and reconnects indefinitely when you restart `umbilical serve`.
- **Safe by default:** only syncs local place files (`game.PlaceId == 0`) in Edit mode — published cloud places are never touched.
- **Responsive at every scale:** switches automatically between stacked vertical layout (floating & narrow 210 px sidebars) and a side-by-side horizontal split when docked at the bottom next to Output.
- **Per-place port pinning:** set the Workspace attribute `UmbilicalPort` in a test place so automated tests never interfere with your open dev Studio.

---

## Quick Start

### 1. Install Umbilical

**With [Rokit](https://github.com/rojo-rbx/rokit) (recommended):**

```bash
rokit add arthurffht/umbilical
```

Or add it directly to your `rokit.toml`:

```toml
[tools]
umbilical = "arthurffht/umbilical@0.1.1" # or the latest tag from Releases
```

**Manual download:** grab `umbilical-<version>-windows-x86_64.zip` from [GitHub Releases](https://github.com/arthurffht/umbilical/releases/latest) and place `umbilical.exe` on your `PATH`.

### 2. Install the Roblox Studio plugin

```bash
umbilical plugin install
```

This installs `Umbilical.rbxm` into `%LOCALAPPDATA%\Roblox\Plugins\` and installs the adaptive Dark/Light Bayonet icon into your local Roblox Studio installation. Restart Roblox Studio once to load it.

> [!TIP]
> You only need to re-run `umbilical plugin install` after upgrading Umbilical (or after a Roblox Studio update to refresh the Ribbon icon).

### 3. Build and live-sync your project

Umbilical reads standard Rojo `default.project.json` (and JSONC) files out of the box:

```bash
# Build a local place file and open it in Roblox Studio
umbilical build default.project.json -o build/Dev.rbxl

# Generate a sourcemap for luau-lsp
umbilical sourcemap default.project.json --include-non-scripts -o sourcemap.json

# Start live sync (the Studio plugin connects automatically)
umbilical serve default.project.json
```

### 4. Run tests in Studio

```bash
# Run inline Luau or a test script in the Studio you already have open
umbilical test --open --eval "return require(game.ServerStorage.Tests.Runner:Clone())()"

# Run in an isolated hidden Studio (does not steal focus or touch your open Studio)
umbilical test default.project.json --hidden --script tests/run.luau

# Run a real Play Solo test through StudioTestService:ExecutePlayModeAsync
umbilical test --open --playtest '{"bench":"DriveBench"}' --json
```

> [!NOTE]
> When neither `--open` nor `--hidden` is passed, `umbilical test` automatically uses your open Studio if `umbilical serve` has a connected client, and otherwise launches an isolated hidden Studio.

---

## MCP for AI Agents

Umbilical includes a stdio [Model Context Protocol](https://modelcontextprotocol.io) server (`umbilical mcp`) that bridges your AI agent directly to `umbilical serve` and Roblox Studio.

### Setup

Add Umbilical to your MCP client configuration (`.mcp.json` for Claude Code, Cursor, VS Code, etc.):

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

> [!IMPORTANT]
> Keep `umbilical serve` running while using live Studio tools (`umbilical_tree`, `umbilical_logs`, `umbilical_eval`, `umbilical_playtest`). Pass `--port <PORT>` or set `UMBILICAL_PORT` if your server runs on a non-default port.

### Available MCP Tools

| Tool | What the agent can do |
|---|---|
| `umbilical_status` | Read sync state (`revision`, connected clients, `inSync`, apply errors, `rebuildNeeded`, log counts). Supports `waitForSync: true` after editing files. |
| `umbilical_tree` | Inspect the live Roblox Studio `DataModel` by `path`, `depth`, `maxNodes`, and `includeProperties` (attributes, tags, common properties, script `Source`). |
| `umbilical_logs` | Query live `LogService.MessageOut` output streamed from Studio with incremental `since`, `level` (`output,info,warning,error`), `contains`, `limit`, and `clear`. |
| `umbilical_eval` | Execute Luau in Studio Edit mode (full plugin/command-bar access, no `LoadStringEnabled` required), returning captured `print`/`warn` output and serialized return values. |
| `umbilical_playtest` | Run `StudioTestService:ExecutePlayModeAsync(args)` in the connected Studio and return the `EndTest(result)` payload plus all logs emitted during the run. |
| `umbilical_test` | Unified test runner (`mode: "auto" \| "open" \| "hidden"`) supporting Edit-mode scripts/code and sequential Play Solo jobs. |

---

## How It Works

```mermaid
flowchart LR
  Files["Project Files<br/>(*.luau, *.meta.json,<br/>default.project.json)"] --> Watcher["C# File Watcher<br/>(0% idle CPU)"]
  Watcher --> Serve["umbilical serve<br/>127.0.0.1:34873"]

  Serve -- "WebSocket JSON<br/>sync · patch · request" --> Plugin["Studio Plugin<br/>Apply · Bridge · Logs · UI"]
  Plugin -- "ack · logs · response" --> Serve

  Plugin <--> Studio["Roblox Studio<br/>Edit DataModel &amp;<br/>StudioTestService"]

  Agent["AI Agent<br/>(Claude / Cursor / VS Code)"] <-- "stdio JSON-RPC 2.0" --> MCP["umbilical mcp"]
  MCP <-- "HTTP /status /logs<br/>/tree /eval /playtest" --> Serve
  CLI["umbilical test"] <-- "--open (HTTP) or<br/>--hidden (RunScript CLI)" --> Serve
  CLI -. "--hidden isolated place" .-> Studio
```

1. **Snapshot-and-diff sync:** Every batch of relevant filesystem events (30 ms debounce, 300 ms max wait) rebuilds the in-memory snapshot (~38 ms for a 112-instance project) and diffs it against the served tree by `(Name, ClassName)`. Branch switches, class changes (`init.luau` added/removed), and deleted folders become ordinary patches.
2. **Zero-idle file watching:** A tiny 5 KB C# `FileSystemWatcher` helper is embedded in `umbilical.exe` and compiled once on first run with Windows' built-in `csc.exe` into `%LOCALAPPDATA%\Umbilical\`.
3. **Full Luau `eval` without `LoadStringEnabled`:** Edit-mode snippets compile inside a disposable `ModuleScript`, supporting full Luau syntax and type annotations while capturing `print`/`warn` synchronously.
4. **Non-intrusive hidden Studio tests:** `--hidden` builds a temporary `.rbxl` with `Workspace.UmbilicalDisableSync = true`, ensures Studio's `StudioDelayRenderThrottleOnFocusLoss` flags are set, launches Studio's official `RunScript` CLI with hidden windows and focus restoration, and cleans up on exit.

---

## Command Reference

<details>
<summary><strong>CLI commands and flags</strong></summary>

```text
umbilical build [PROJECT] -o <FILE>
    Build a .rbxl, .rbxlx, .rbxm, or .rbxmx from a project.

umbilical sourcemap [PROJECT] [-o <FILE>] [--include-non-scripts] [--absolute]
    Generate a luau-lsp sourcemap (writes to stdout when -o is omitted).

umbilical serve [PROJECT] [--port <PORT>]
    Watch files and sync live into Roblox Studio (default port: servePort or 34873).

umbilical test [PROJECT] [options]
    --open               Require the open Studio connected to `umbilical serve`
    --hidden             Always launch a fresh hidden Studio (official RunScript CLI)
    --show               Keep the launched Studio window visible (debugging)
    --script <FILE>      Luau script file to run in Edit mode (repeatable)
    --eval <CODE>        Inline Luau code to run in Edit mode (repeatable)
    --playtest <JSON>    Arguments for StudioTestService:ExecutePlayModeAsync (repeatable)
    --timeout <SECONDS>  Timeout per step in seconds (default: 150)
    --port <PORT>        Port of `umbilical serve` when using --open
    --json               Print structured JSON report to stdout

umbilical mcp [PROJECT] [--port <PORT>]
    Start the MCP server over stdio (newline-delimited JSON-RPC 2.0).

umbilical plugin install
    Install Umbilical.rbxm and the Dark/Light Studio icons.

umbilical version
    Print the version.
```

</details>

<details>
<summary><strong>HTTP API exposed by <code>umbilical serve</code> (127.0.0.1:&lt;port&gt;)</strong></summary>

| Endpoint | Description |
|---|---|
| `GET /status` | Full JSON status: project, revision, instance count, clients, `inSync`, apply errors, warnings, `rebuildNeeded`, log counts. |
| `POST /sync/wait` | Wait until no snapshot is pending and a connected client has acknowledged the latest revision. |
| `GET /logs` | Query streamed Studio Output (`?since=&level=&contains=&limit=&clientId=`). |
| `POST /logs/clear` | Clear the in-memory log buffer (sequence numbers remain monotonic). |
| `POST /tree` | Inspect the live DataModel (`{ path, depth, maxNodes, includeProperties }`). |
| `POST /eval` | Run Luau in Edit mode (`{ code, timeout }`). |
| `POST /playtest` | Run `StudioTestService:ExecutePlayModeAsync` (`{ args, timeout, retries }`). |
| `POST /stop` | Gracefully shut down the server (exit code 0). |

See [docs/protocol.md](docs/protocol.md) for the complete WebSocket and HTTP specification.

</details>

---

## Benchmarks

Measured on Windows 10 (i7-3770, 16 GB RAM) against [Subframe](https://github.com/arthurffht/subframe) (112 instances, 214 KB place):

| Operation | Measurement |
|---|---|
| `umbilical build` (cold exe) | **105 ms** (byte-identical to Rojo 7.7.1 at 97 ms) |
| `umbilical sourcemap --include-non-scripts` | **94 ms** (Rojo 7.7.1: 99 ms) |
| Live patch latency (file save → client patch) | **47 ms** median (includes 30 ms debounce) |
| Branch switch (41 files replaced at once) | **110–146 ms** |
| Idle CPU (`umbilical serve` + C# watcher) | **0%** (31 MB combined RAM) |
| Standalone release zip | **5.6 MB** (single `umbilical.exe` with embedded plugin & icons) |

---

## Development

Requires [Rokit](https://github.com/rojo-rbx/rokit) on Windows 10/11 (`rokit install` provides `lune`, `stylua`, `darklua`, `luau-lsp`, and upstream `rojo` for the parity gate):

```bash
# Format check, types (CLI + Roblox plugin), unit tests, Rojo parity, serve & MCP tests
lune run scripts/check.luau

# Also build build/umbilical.exe and verify every test against the compiled binary
lune run scripts/check.luau --exe

# Also run the full end-to-end suite in a real hidden Roblox Studio
lune run scripts/check.luau --exe --studio
```

Design notes and phase logs live in [`docs/`](docs/): [spike.md](docs/spike.md) · [phase2.md](docs/phase2.md) · [phase3.md](docs/phase3.md) · [protocol.md](docs/protocol.md).

## License

Mozilla Public License 2.0 ([LICENSE](LICENSE)).
