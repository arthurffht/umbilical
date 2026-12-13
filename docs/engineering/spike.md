# Phase 1: technical spike (2026-12-01)

**Verdict: go.** Every piece Umbilical needs works with Lune 0.11 on Windows 10, measured on the dev machine
(i7-3770, 16 GB, Roblox Studio 0.749).

| Spike | Result |
|---|---|
| A. WebSocket, Lune server to Studio (`HttpService:CreateWebStreamClient`) | Connects in 0.5 s. 50/50 pings, median round trip **0.27 ms**. A 150 KB script patch sent, applied and acknowledged in **7.2 ms** (Studio applied it in 1.5 ms) and `require` of the synced module returned 42. Clean close (1000). |
| B. Build and sourcemap parity with Rojo 7.7.1 ([spike-build.md](spike-build.md), done by Gemini 4 Hydrogen, reviewed) | Subframe place: **IDENTICAL, 112 instances**. Release model: IDENTICAL, 63 instances, **byte-identical .rbxm**. Sourcemap: IDENTICAL, 112 nodes. Lune 95 ms for place + sourcemap vs Rojo 107 + 114 ms. Mutation check: the comparer reports a changed `Source` and a changed `Gravity` and exits 1. |
| C. File watching | Polling in Lune: 100 files, 23 ms per scan, about 15 % of a core at a 200 ms interval: rejected. PowerShell FileSystemWatcher helper: no idle CPU but +75 MB RAM: rejected. **C# helper ([`Watch.cs`](../../spike/watch/Watch.cs), built with the `csc.exe` that ships with Windows): 5 KB, 13 MB RAM, no idle CPU, ready in 25 ms, a new file seen in 1.2 ms, exits with its parent.** |
| D. Single executable | `lune build` gives a 14.6 MB exe; the Lune process idles at about 10 MB of RAM. |
| E. MCP over stdio | initialize, tools/list and tools/call answered; the Claude Code CLI reports the server **Connected**; it exits when stdin closes. |
| F. Autonomous Studio (Subframe `lune run test`) | Official Studio CLI with hidden windows, focus handed back, `StudioDelayRenderThrottleOnFocusLoss` flags: specs and benches pass with no focus changes. |

## Findings to carry into phase 2
- The spike ran the WebSocket client in the RunScript (command bar) context. From a plugin, Studio will likely ask
  once for HTTP permission to 127.0.0.1 (as it does for Rojo): verify with the user present.
- Studio refuses a script `Source` of 200,000 characters or more: Umbilical must report such files clearly.
- `BasePart.Position` is not serialized by Rojo or Lune (it derives from `CFrame`): projects must set `CFrame`.
  This hid a Subframe bug (baseplate and spawn at the origin), fixed in subframe#6. Umbilical must support Rojo's
  explicit `CFrame` form `{ "CFrame": { "position": [...], "orientation": [[...], [...], [...]] } }`.
- Lune: `stdio.readLine()` returns `""` at end of input; `ws:next()` returns nil once closed; `ServeHandle` methods
  use `:`; the 0.11 typedefs lack some Roblox datatypes (casts to `any`).

## Architecture for phase 2
- `umbilical.exe`: the tool, Luau on Lune, compiled with `lune build`.
- `umbilical-watch.exe`: the 5 KB C# watcher, compiled in CI with `csc.exe`, shipped in the same release.
- Studio plugin (Luau): WebSocket client, applies patches, runs tests through StudioTestService, streams filtered
  logs, compact UI, local places only, no prompts.
- Project file: the same Rojo-compatible `default.project.json` (subset used by Subframe + explicit `CFrame`).

## Phase 2 plan: parity, so Subframe drops Rojo
1. `umbilical build` and `umbilical sourcemap` from spike B, plus `CFrame`. Gate: IDENTICAL against Rojo for Subframe.
2. `umbilical serve`: watcher events, tree diff, patch protocol over the WebSocket; full resync on connect; branch
   switches and deleted folders are ordinary diffs.
3. Plugin v0: connect, reconnect forever, apply patches, minimal status widget, refuse non-local places.
4. Windows release workflow: zip with both executables and the plugin; installed by Rokit (`arthurffht/umbilical`).
5. Subframe switches to Umbilical (`rokit.toml`, `lune run studio`), `check` and `test` green; the Rojo fork is
   retired.

Phase 3: `umbilical test` in the Studio you have open, `umbilical mcp` tools, log streaming, plugin UI design and
icon.
