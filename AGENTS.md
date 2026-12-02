# Umbilical: instructions for coding agents

Umbilical is a sync, build, test and MCP bridge between files, AI agents and Roblox Studio, written in Luau for the
Lune runtime (see README.md). It replaces Rojo for [Subframe](https://github.com/arthurffht/subframe).

## Status
- Phase 1 (technical spike) is done: results, decided architecture and the phase 2 plan are in `docs/spike.md`.
  Read it first. The spike code in `spike/` is reference only.
- **Phase 2 (now): parity, so Subframe drops Rojo.** Steps, in order (each one tested before the next):
  1. `umbilical build` + `umbilical sourcemap` (from `spike/build`, plus Rojo's explicit `CFrame` form).
     Gate: IDENTICAL against `rojo build` / `rojo sourcemap` for Subframe (`spike/build/compare*.luau`).
  2. `umbilical serve`: native watcher events -> tree diff -> patch protocol over a WebSocket on 127.0.0.1; full
     resync on connect; branch switches and deleted folders are ordinary diffs.
  3. Studio plugin v0: connect, reconnect forever, apply patches, minimal status widget, refuse non-local places.
  4. Windows release workflow (GitHub Actions, windows-latest): one zip with `umbilical.exe` (`lune build`),
     `umbilical-watch.exe` (`csc.exe` from `spike/watch/Watch.cs`) and the plugin; installable by Rokit.
  5. Subframe switches to Umbilical (`rokit.toml`, `.lune/studio.luau`), its `lune run check` and `lune run test`
     pass; then the Rojo fork is retired.
- Phase 3 (later): tests in the Studio you have open, `umbilical mcp` tools, log streaming, plugin UI design, icon.

## Working with the user
- Talk to the user in Brazilian Portuguese. Code, comments, docs and commit messages are in English.
- Act directly. Ask first only before something hard to undo or visible to others: publishing a release, making the
  repository public, deleting things you did not create, changing the Subframe repository beyond the step 5 switch.
- Report briefly: what changed, what you measured (numbers), what you did not verify.

## Planning and delegating (T3 Code)
- The planner thread (Claude Opus) designs, reviews and verifies. For a well-specified, mechanical piece it calls
  `delegate_task` with target `{ providerInstanceId: "antigravity", model: "gemini-4-hydrogen" }`,
  `isolation: "worktree"`, `role: "implementation"`, and a self-contained task: goal, files it may touch, how to
  verify. The executor runs the checks, commits on its branch, never pushes or merges, and stops to report when
  blocked. The planner reviews the diff (and plants a mutation when a checker is involved) before merging.
- One agent per checkout.

## Code
- Luau with `--!strict`, tabs, StyLua. Target layout: `src/` (the tool), `plugin/` (Studio plugin), `watch/`
  (C# watcher). Lune 0.11 type definitions: `~/.lune/.typedefs/0.11.1/`.
- Run from the repository root: `lune run <script>`; Rokit provides `lune`, `stylua` and (for comparisons) `rojo`.
- Windows 10 and 11 only. Use `127.0.0.1`, never `localhost`. C# compiler: `C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe`.
- Reference project: Subframe at `C:\Users\arthu\Documents\Projects\subframe`. Read it; change it only in step 5.
  Studio verification without a window: in Subframe, `lune run test [--bench DriveBench]` (hidden Studio through
  its official CLI).

## Facts learned in phase 1 (do not rediscover)
- Studio refuses a script `Source` of 200,000 characters or more.
- `BasePart.Position` is not serialized (Rojo and Lune): use `CFrame`.
- `HttpService:CreateWebStreamClient(Enum.WebStreamClientType.WebSocket, { Url = "ws://127.0.0.1:PORT" })` works in
  Studio (at most 4 clients); a plugin will probably get a one-time HTTP permission prompt for 127.0.0.1.
- Lune: `stdio.readLine()` returns `""` at end of input; `ws:next()` returns nil once closed; `ServeHandle:stop()`;
  no file watching API (hence the C# watcher); `lune build` makes a 14.6 MB standalone exe.
- A hidden or unfocused Studio throttles itself unless `StudioDelayRenderThrottleOnFocusLoss` is set in
  `ClientSettings/ClientAppSettings.json` (Subframe's `.lune/test.luau` writes it).
