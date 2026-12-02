# Phase 3: Studio testing, MCP tools, log streaming, plugin UI and icon

Built on top of phase 2 ([phase2.md](phase2.md)); wire and HTTP protocol in [protocol.md](protocol.md).

## What changed

### 1. Live bridge and log streaming (`src/serve.luau`, `plugin/Logs.luau`, `plugin/Bridge.luau`)
Additive extensions to protocol v1 (backward-compatible; clients advertise `capabilities: ["logs", "rpc"]` in `hello`,
and older v0.1.x plugins get an immediate upgrade hint instead of timing out):

- **Log streaming**: `plugin/Logs.luau` subscribes to `LogService.MessageOut` and flushes batches every 100 ms over the
  existing WebSocket (`type: "logs"`). `umbilical serve` retains a 2,000-entry ring buffer with monotonic sequence
  numbers (`GET /logs?since=&level=&contains=&limit=&clientId=`, `POST /logs/clear`).
- **Sync barrier**: `POST /sync/wait` waits until no file snapshot is pending and a connected Studio client has
  acknowledged the latest revision.
- **Bidirectional RPC (`request` / `response`)**:
  - `POST /tree` -> `Bridge` walks the live DataModel (`path`, `depth`, `maxNodes`, `includeProperties`), returning
    attributes, tags, common properties and script `Source` (full at `depth: 0`, preview otherwise).
  - `POST /eval` -> `Bridge` compiles and executes Luau in Edit mode via a disposable `ModuleScript` (full Luau syntax,
    no `LoadStringEnabled` required), captures `print`/`warn` output, serializes Roblox types safely to JSON, and
    reports compile/runtime errors cleanly.
  - `POST /playtest` -> `Bridge` runs `StudioTestService:ExecutePlayModeAsync(args)` in the open Studio (with
    settle-retry) and returns the `EndTest(result)` payload plus logs emitted during the playtest.
  - Pending RPCs fail immediately if the Studio client disconnects.

### 2. `umbilical test` (`src/test.luau`, `src/lib/studio_runner.luau`)
Runs Edit-mode scripts (`--script`, `--eval`, or auto-discovered `*.spec` modules) and/or Play Solo tests
(`--playtest <JSON>`, repeatable) in either:
- **Open Studio** (`--open`, or automatic when `umbilical serve` has a connected client): waits for `/sync/wait`, then
  executes via `/eval` and `/playtest` right inside the Studio you already have open.
- **Hidden Studio** (`--hidden`, `--show`, or automatic fallback): builds a temporary `.rbxl` (with
  `Workspace.UmbilicalDisableSync = true` so a running `serve` never cross-syncs into it), ensures
  `StudioDelayRenderThrottleOnFocusLoss` flags are set in Studio's `ClientAppSettings.json`, and runs Studio via its
  official `RunScript` CLI through the embedded PowerShell helper (`src/lib/studio_runner.luau`).

### 3. `umbilical mcp` (`src/mcp.luau`)
JSON-RPC 2.0 MCP server over stdio (`initialize`, `notifications/initialized`, `ping`, `tools/list`, `tools/call`),
exiting cleanly on stdin EOF, exposing six tools:
- `umbilical_status` (with optional `waitForSync`)
- `umbilical_tree`
- `umbilical_logs` (filtered by `since`, `level`, `contains`, `limit`, optional `clear`)
- `umbilical_eval`
- `umbilical_playtest`
- `umbilical_test` (`auto` / `open` / `hidden`)

### 4. Plugin UI redesign and custom icon (`plugin/UI.luau`, `assets/icon.svg`, `assets/icon.png`)
- Custom motorsport telemetry coupler icon (`assets/icon.svg`, `assets/icon.png`, 6,328 bytes), embedded into the binary
  by `scripts/plugin.luau` and installed into Studio's `content/textures/Umbilical/icon.png` by
  `umbilical plugin install` (with a vector `"U"` fallback hidden as soon as `ImageLabel.IsLoaded` is true).
- Redesigned DockWidget (`UmbilicalStatusV2`, `348 × 348`, min `286 × 280`), theme-aware for Studio Dark and Light
  themes (deriving distinct muted text and hairline borders from the active theme palette because Studio 0.749 maps
  `SubText == MainText` and `Border == Titlebar` in Dark mode): header with icon, version and semantic status pill;
  telemetry summary card (`Revision`, `Instances`, `Logs`, `UIFlexItem` equal-width cells); conditional diagnostics
  banner; port input with `PINNED` badge and `Reconnect` button; flex-filled scrollable `RECENT ACTIVITY` feed.

## Verification
- `lune run scripts/check.luau --exe --studio`: formatting, `luau-lsp` types (CLI + Roblox plugin), unit tests, Rojo
  parity (source & exe), serve end-to-end including logs/RPC/disconnect (source & exe), MCP stdio end-to-end across all
  6 tools (source & exe), and full real Roblox Studio end-to-end (sync, live logs, `/tree`, `/eval`, `umbilical test --open`
  with Play Solo, `umbilical mcp` against real Studio, and `umbilical test --hidden` with Play Solo).
- Live UI geometry audit inside real Roblox Studio (`PluginGuiService.Umbilical`) for both healthy and error states:
  `ImageLabel.IsLoaded == true`, `TextFits == true` on every label, positive non-overlapping bounds (`0` audit issues).
- Packaging dry run (`lune run scripts/package.luau`): produces `umbilical-0.2.0-windows-x86_64.zip`, `Umbilical.rbxm`
  and `SHA256SUMS`.
