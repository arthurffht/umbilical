# Umbilical: instructions for coding agents

Umbilical is a sync, build, test and MCP bridge between files, AI agents and Roblox Studio, written in Luau for the
Lune runtime (see README.md). It replaces Rojo for [Subframe](https://github.com/arthurffht/subframe).

## Status
- Phase 1 (technical spike) is done: results, decided architecture and the phase 2 plan are in `docs/spike.md`.
  Read it first. The spike code in `spike/` is reference only.
- Phase 2 (done, 2026-12-01): parity, so Subframe drops Rojo. Steps, in order (each one tested before the next):
  1. Done (2026-12-01, `docs/phase2.md`): `umbilical build` + `umbilical sourcemap`, same bytes as Rojo 7.7.1
     for Subframe and `tests/fixtures/full`. Gate: `lune run tests/parity.luau` (keep it green in every step).
  2. Done (2026-12-01, `docs/phase2.md`, protocol in `docs/protocol.md`): `umbilical serve`. Test:
     `lune run tests/serve.luau` (Lune client mirroring the tree).
  3. Done (2026-12-01, `docs/phase2.md`): Studio plugin v0 in `plugin/`, `umbilical plugin install`. Test in a real
     hidden Studio: `lune run tests/studio.luau` (or `scripts/check.luau --studio`).
  4. Done (2026-12-01, `docs/phase2.md`): CI and release workflows; v0.1.0 published (the repository is now
     public) and installed with Rokit (`arthurffht/umbilical@0.1.0`).
  5. Done (2026-12-01, `docs/phase2.md`): Subframe uses `arthurffht/umbilical@0.1.1` (PR #8 merged); the Rojo fork,
     its local clone and its Studio plugin are deleted. **Phase 2 is done.**
- **Phase 3 (done, 2026-12-01, `docs/phase3.md`):** tests in the Studio you have open (`umbilical test --open` /
  `--hidden`), `umbilical mcp` tools (status, tree, logs, eval, playtest, test), live `LogService.MessageOut`
  streaming, redesigned theme-aware plugin UI (`plugin/UI.luau`) and custom icon (`assets/icon.png`).
- **Phase 4 (done, 2026-12-02, `docs/phase4.md`):** every Rojo file type and project feature (middlewares in
  `src/lib/middleware/`), references, `build --watch/--plugin`, `sourcemap --watch`, serve writes `sourcemap.json`
  and serves model projects. Gates: Rojo's 47 build tests and the 8-project corpus (`tests/corpus.json`), same bytes:
  `lune run tests/parity.luau --corpus --strict`.
- **Phase 5 (done, 2026-12-02, `docs/phase5.md`, released as v0.4.0):** macOS on Apple Silicon (experimental: built
  and tested on CI without Studio, never run on a real Mac), native helpers (Zig, Swift), incremental `serve` (phase
  6's speed work), 25 review fixes (`docs/phase5-review.md`), icons, status icon, release layout.
- v0.5.0 (2026-12-08): the plugin syncs published (cloud) places after Enable Sync is clicked.
- **Phases 6 to 11 (next, `docs/roadmap.md`, proposed 2026-12-08):** every platform Rojo ships (Linux, ARM) and the
  Rojo bug suite (6), Roblox cloud: publish, cloud tests, assets (7), one tool instead of the toolchain (8), safe
  two-way sync (9), agents and editors (10), 1.0 (11). Each phase has a measured gate; the scoreboard there defines
  "better than Rojo", now also against Roblox's own Script Sync and Studio MCP.
- **Phase 6 (in progress on branch `phase6`, `docs/phase6.md`):** Linux x64/arm64, Windows on Arm and Intel Macs
  (experimental: tested only on GitHub's runners, no hardware), the Rojo bug suite (`tests/rojobugs.luau`), the
  Studio panel redesigned on Roblox's UI styling (StyleSheet, StyleQuery) and a new README with generated pictures
  (`scripts/screenshots.luau`, `scripts/readme-art.luau`).

## Working with the user
- Use the contributor's configured Git identity. Keep credit for human co-authors. Do not add AI tools as
  authors or co-authors. Describe material AI assistance and human verification in the PR when relevant.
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
- Luau with `--!strict`, tabs, StyLua. Layout: `src/` (the tool; `src/lib/snapshot.luau` is the instance tree that
  build, sourcemap and serve share), `tests/` (unit, Rojo parity, fixtures), `scripts/` (`check`, `exe`, `icons`); `plugin/` (Studio plugin, Roblox Luau; type-checked against
  Roblox definitions pinned in `scripts/check.luau`). The native helper `umbilical-native` (file watching, link resolution, hidden
  Studio, opening files) is in `native/` (Zig on Windows and Linux, Swift on macOS), built and embedded by `scripts/native.luau`
  (also run by `check` and `exe`; the Zig toolchain is cached in `%LOCALAPPDATA%\Umbilical\tools`) and located by
  `src/lib/native.luau`. Lune 0.11 type definitions: `~/.lune/.typedefs/0.11.1/`.
- Before committing: `lune run scripts/check.luau` (StyLua, `luau-lsp analyze`, unit tests, parity with Rojo; add
  `--exe` to also build and test `build/umbilical.exe`).
- Run from the repository root: `lune run <script>`; Rokit provides `lune`, `stylua`, `darklua`, `luau-lsp` and
  (for the parity gate) `rojo`. Rojo 7.7.1's source (https://github.com/rojo-rbx/rojo/tree/v7.7.1): read it to match its
  behaviour exactly.
- Platforms: Windows 10/11 x64 and macOS 13+ on Apple Silicon (from phase 5); from phase 6, experimental Linux
  (x64, arm64), Windows on Arm and Intel Macs, tested only on CI. Use `127.0.0.1`, never `localhost`.
- Reference project: Subframe at `C:\Users\arthu\Documents\Projects\subframe`. Read it; change it only in step 5.
  Studio verification without a window: in Subframe, `lune run test [--bench DriveBench]` (hidden Studio through
  its official CLI).

## Facts learned (do not rediscover)
- Studio refuses a script `Source` of 200,000 characters or more.
- `BasePart.Position` is not serialized (Rojo and Lune): use `CFrame`.
- `HttpService:CreateWebStreamClient(Enum.WebStreamClientType.WebSocket, { Url = "ws://127.0.0.1:PORT" })` works in
  Studio (at most 4 clients); a plugin will probably get a one-time HTTP permission prompt for 127.0.0.1.
- Lune: `stdio.readLine()` returns `""` at end of input; `ws:next()` returns nil once closed; `ServeHandle:stop()`;
  no file watching API (hence the native helper); `lune build` makes a 14.6 MB standalone exe.
- A hidden or unfocused Studio throttles itself unless `StudioDelayRenderThrottleOnFocusLoss` is set in
  `ClientSettings/ClientAppSettings.json` (Subframe's `.lune/test.luau` writes it).
- A `lune build` executable is Lune's PE image followed by the payload (found from the end of the file, `cr3sc3nt`
  magic). Updating Windows resources drops the payload: `scripts/exe.luau` splits it off and appends it again.
- Artwork changes (`assets/*.svg`) need `lune run scripts/icons.luau`; `check.luau` fails while
  `assets/generated/` is stale.
- `lune build` does not follow `require` ("require is not supported in this context"): bundle with darklua first
  (`scripts/exe.luau`, `.darklua.json`).
- Lune's `Instance:SetAttribute` stores whole numbers as Int32 (`2^40` reads back as 0): builds write
  `AttributesSerialize` themselves (`src/lib/attributes.luau`).
- A Lune `fs` call costs about 0.05 ms; list each folder once (`src/lib/vfs.luau`) instead of probing files.
- Lune's `serde` decompresses LZ4 frames only; Roblox files use raw LZ4 blocks (`tests/lib/chunks.luau`).
- Killing a child started through a Rokit shim (`lune`, `rojo`) kills only the shim; the real process keeps the
  pipes open. Stop `umbilical serve` with `POST http://127.0.0.1:<port>/stop`.
- Studio's RunScript CLI mode loads installed plugins, and the plugin's WebSocket to 127.0.0.1 needed no permission
  prompt: `tests/studio.luau` tests the plugin in a hidden Studio. A place pins its server port with the Workspace
  attribute `UmbilicalPort`, so tests never sync into a Studio you have open.

- Lune's property setter quantizes `Vector3` and `CFrame` values to 1/65536 (`0.123456789` reads back as
  `0.123458862`, `1e-6` as 0); other types keep full f32 precision. `src/lib/dom.luau` creates such instances through
  `roblox.deserializeModel` of a small XML document to keep Rojo's exact bytes.
- Rojo's and Lune's XML output (`.rbxlx`/`.rbxmx`) use sequential referents, so equal builds give equal bytes; Lune's
  XML reader rejects control characters such as U+0010 that Rojo writes in scripts.
- Parallel worktrees run the same tests at once: never hard-code a port in a test (tests/serve.luau picks a free one).
- The parity gate's `--corpus` fetches 8 projects into `build/corpus/` (first run about 3 minutes, then cached).
- Lune's `deserializeModel` recognises XML only when the text starts with `<roblox`: strip a BOM, `<?xml ...?>` and
  comments first (`src/lib/middleware/rbxm.luau`). It cannot decode TweenInfo (0x24) or InstanceHandle (0x25)
  attributes: `GetAttributes()` is then empty, and builds keep the raw bytes.
- Lune's `process.exec`/`process.create` do not pass on changes made to `process.env` at run time: give them
  `{ env = ... }`. `process.exec` with `stdio.stdin` sometimes gives the child no input while other processes run
  (11 of 40 calls): use `process.create`, `stdin:write`, `stdin:close`.
- A Lune property read costs about 3.3 µs, 18 µs when it fails (no default value): read defaults once per class
  (`src/lib/tree.luau`).
- Roblox UI styling (plugin/UI.luau): a property set from code wins over every StyleRule, and reading a property
  returns that value, not the styled one: never set a styled property from code, and read styled values with
  `GetStyled`. The descendant selector is `>>` (a space does not work). A StyleQuery tests the AbsoluteSize of its
  parent; `MaxSize` is strict, `MinSize` inclusive.
- A wrapped TextLabel with AutomaticSize Y stays one line high inside a horizontal UIListLayout whose frame has a
  scale width, and a ScrollingFrame's UIPadding moves scale-sized children without narrowing them (measured in a
  hidden Studio): plugin/UI.luau places such rows by hand and pads the lists, not the ScrollingFrame.
- From a RunScript script in a visible Studio, setting `settings().Studio.Theme` or calling `CaptureFocus` crashes
  Studio ("HardAssert (UIContext::requireUIContext not on UI thread)"); setting the theme would also change your
  preference. The panel's `TestTheme` and `TestPort` attributes stand in for them.
- Floating plugin widgets are top-level windows without a title (Qtitan): `scripts/screenshots.luau` finds the
  panel's window by hiding and showing the widget. A parked, unfocused Studio sometimes keeps showing the panel as
  it was, even after a resize: `scripts/capture-window.ps1 -Expect` checks the theme and captures again.
- On GitHub's windows-11-arm runner Rokit and Lune are x64 builds run emulated (`process.arch` is x86_64): the
  workflows set `UMBILICAL_TARGET=windows-aarch64`, and `platform.target()`, Zig and `lune build --target` follow it.
