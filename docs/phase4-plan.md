# Phase 4 plan (proposal): Umbilical for any project, one tool instead of a toolchain

Status: proposal, 2026-12-02. Nothing here is built yet; the decisions at the end are the user's.

## The question
1. Can Umbilical serve any Roblox project, not only Subframe?
2. Can one tool replace the Rokit toolchain (Lune, StyLua, Selene, luau-lsp, darklua, Blink, Rojo), so a project
   installs one thing?

## What we have (v0.2.0)
- Rojo 7.7.1 parity for the subset Subframe and `tests/fixtures/full` use: byte-identical builds and sourcemaps.
- `serve` + Studio plugin, `test` (open or hidden Studio), `mcp`, `logs`, `eval`, `status`, `doctor`.
- Windows only (C# watcher compiled with Windows' `csc.exe`; Studio paths; release zip for Windows x64).
- Not supported, reported as errors: `.json` modules, `.model.json`, `.rbxm`/`.rbxmx` inside the tree, `.csv`,
  `.toml`, `.yaml`, `syncRules`, Rojo references (`Rojo_Target_*`), rarer value types (Faces, Axes, Ray, Region3,
  OptionalCFrame, SharedString, ...), `serve` of a non-DataModel project, `build --plugin`, `sourcemap --watch`.
- `serve` rebuilds the whole snapshot on every change: 38 ms for Subframe (112 instances). Linear extrapolation
  (not measured) gives about 1.7 s for 5,000 instances, too slow for a large game.

## Measured facts behind the plan
Binaries Rokit downloads today (Windows x64, `~/.rokit/tool-storage`):

| Tool | Language | License | Size |
|---|---|---|---:|
| umbilical 0.1.1 | Luau on Lune | MPL-2.0 | 14.1 MB |
| lune 0.11.1 | Rust | MPL-2.0 | 14.0 MB |
| blink 0.18.9 | **Luau on Lune** | MIT | 13.6 MB |
| luau-lsp 1.70.1 | C++ | MIT | 17.0 MB |
| stylua 2.6.0 | Rust | MPL-2.0 | 8.6 MB |
| darklua 0.19.0 | Rust | MIT | 8.3 MB |
| selene 0.32.0 | Rust | MPL-2.0 | 7.8 MB |

Subframe downloads 7 tools, 83.4 MB. Three of them (umbilical, lune, blink) are the same Lune runtime (about 14 MB
each) with different Luau on top.

Spike (2026-12-02, scratch): a `lune build` executable cannot use `require` on files ("require is not supported in
this context"), but a small custom `require` (relative paths through `@lune/luau`'s `load`, with `@lune/*` passed
to the runtime) ran a two-file script in 0.9 ms. So `umbilical.exe` can run project scripts: it can replace `lune`.

## What not to do, and why
- **Rewrite StyLua, Selene, luau-lsp or darklua in Luau.** They are large, maintained by others and change every
  month; luau-lsp contains the Luau type checker. A rewrite would be years of work and always behind.
- **Embed all binaries inside umbilical.exe.** It would be about 70 MB, every StyLua or luau-lsp release would need
  an Umbilical release, and a project could not pin a different version. Licenses would allow it (MPL-2.0 and MIT,
  with notices), but the coupling is the problem.

## What to do instead
**Umbilical becomes the only thing a project installs.** It absorbs what is Luau (Lune, Blink, Rojo), and it manages
the native tools: pinned versions with sha256 in a lockfile, downloaded on first use from their official releases
into one shared cache, run through one set of commands.

| Today | With phase 4 |
|---|---|
| `rokit.toml` with 7 tools, `rokit install` | `umbilical.toml` (project + tools) and `umbilical.lock`; install Umbilical once |
| `lune run check` | `umbilical run check` (same scripts, the Lune runtime inside Umbilical) |
| `blink net/x.blink` | `umbilical blink net/x.blink` (Blink is Luau: it runs inside Umbilical) |
| `stylua`, `selene`, `luau-lsp analyze` called by hand | `umbilical fmt`, `umbilical lint`, `umbilical types`, or `umbilical check` for all |
| 83.4 MB, 7 downloads | 55.8 MB: Umbilical plus the 4 native tools, fetched only when a command needs them |

## Milestones (each with a gate, in this order)

### A. Rojo coverage: any Rojo project builds and serves the same
- `.json` modules, `.model.json(c)`, `.rbxm`/`.rbxmx` in the tree, `.csv` localization tables, `.toml`, `.yaml`,
  `syncRules`, Rojo references (`$id`, `Rojo_Target_*`), the remaining value types; `serve` of a model or plugin
  project; `build --plugin`; `sourcemap --watch` (for luau-lsp in editors).
- Gate: the parity gate on a corpus of 5 to 10 open-source Rojo projects of different shapes (a game, a library
  with Wally packages, a plugin, a large monorepo), each pinned by commit: binary builds byte-identical to Rojo
  7.7.1, sourcemaps identical, `tests/serve.luau` on each.
- Rojo's source is the specification, so this is well specified and mechanical: delegate per AGENTS.md, one file
  type per task, the planner reviews and plants a mutation each time.

### B. Scale: large projects stay fast
- Incremental snapshot: invalidate only the folders and files that changed (the vfs cache and relevant paths
  already know which instances a path affects), diff only the affected subtrees.
- Gate: a 5,000-file generated project and the largest corpus project: patch under 100 ms after a change, full sync
  of 20,000 instances in Studio measured, memory measured.

### C. One tool instead of the toolchain (the main ask)
1. `umbilical run <script>` with Lune's semantics: `require` by path, `.luaurc` aliases, `init.luau`, `@lune/*`,
   `@self`; the script folder as in Lune (`.lune/`). Gate: Subframe's `.lune` scripts (check, test, build, studio,
   tune) run unchanged.
2. Tool manager: `[tools]` in `umbilical.toml` (`stylua = "johnnymorganz/stylua@2.6.0"`), `umbilical.lock` with the
   asset URL and sha256 per platform, a cache in `%LOCALAPPDATA%\Umbilical\tools`, downloads only through HTTPS
   with the hash checked, GitHub token optional (rate limits). `umbilical tool run stylua ...` and the tools on
   `PATH` for scripts. Import from `rokit.toml`, `aftman.toml` and `foreman.toml`.
3. Unified commands: `umbilical fmt`, `lint`, `types` (luau-lsp with the Roblox definitions pinned by hash and the
   sourcemap Umbilical writes itself), `check` (all of them, one report, JSON for agents).
4. Luau tools run in-process: Blink first (pinned source, MIT notice kept).
5. Install without Rokit: a one-line PowerShell installer and `umbilical self update`; Rokit keeps working.
- Gate: Subframe with only Umbilical installed: `umbilical run check`, `umbilical run test`, release build and CI all
  green; downloads and first-run time measured against today's 83.4 MB.

### D. New projects in one command
- `umbilical init` with templates (game, library/package, plugin): project file, `umbilical.toml`, `.luaurc`,
  StyLua/Selene configs, a GitHub Actions workflow, an AGENTS.md for coding agents.
- Gate: each template builds, passes `umbilical check` and syncs into a hidden Studio in CI.

### E. Other platforms (only if wanted: decision 1)
- A small cross-platform watcher (Rust `notify`, built in CI and embedded per platform; Windows keeps `csc.exe`),
  Studio paths on macOS, a release matrix (Windows x64, macOS arm64/x64, Linux x64 for CI-only commands).
- Gate: CI matrix green, `tests/serve.luau` on macOS, the Studio test on a Mac.

### Later, not in phase 4
- Packages (Wally, pesde): manage their binaries like the other tools rather than reimplement a registry.
- Studio to files (syncback) for models and maps edited in Studio.

## Decisions for the user
1. **Platforms:** stay Windows only (as now), or add macOS (most Roblox developers not on Windows use a Mac) and
   Linux for CI? Recommendation: macOS too, after A and C.
2. **Configuration:** a new `umbilical.toml` (recommended; `rokit.toml` imported once), or keep reading `rokit.toml`?
3. **Order:** A (Rojo coverage) then C (one tool), with B alongside A. Or C first, because Subframe benefits at once?
   Recommendation: A first: without it, most other Rojo projects stop at their first `.model.json` or `.rbxm`.
