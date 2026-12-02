# Roadmap to 1.0: better than Rojo on every count

Status: decided 2026-12-02 (phases 4 to 9). Platforms: **Windows 10/11 x64 and macOS 13+ on Apple Silicon (arm64)**.
No Intel Mac, no Linux desktop. Each phase ends with a gate that is measured, not argued, and a release.

## The scoreboard
Umbilical is "better than Rojo" only where this table says so with a number. `tests/bench.luau` (phase 6) fills it
for Rojo 7.7.1 and Umbilical on the same machine, and the README shows the latest run.

| Count | Rojo 7.7.1 | Umbilical 1.0 target | Measured by |
|---|---|---|---|
| Project compatibility | reference | every Rojo project, the same bytes | corpus parity gate (phase 4) |
| Build and sourcemap time | reference | equal or faster on every corpus project | `tests/bench.luau` |
| Change to Studio latency | HTTP long-poll | p95 under 100 ms at 5,000 files | `tests/bench.luau` + Studio test |
| Sync you can trust | no acknowledgement; serve panicked on removed folders | every revision acknowledged, `inSync` in `/status`, resync on reconnect, 24 h churn soak with zero drift | soak test (phase 9) |
| Studio to files | `rojo syncback` from a place file, offline | live two-way for models, maps and UI, no data loss | round-trip tests (phase 8) |
| Tools to install | Rojo + Rokit + Lune + StyLua + Selene + luau-lsp + ... | Umbilical only | Subframe with one tool (phase 7) |
| Tests in Studio | none | open or hidden Studio, playtests, JSON report | `umbilical test` (done in phase 3) |
| AI agents | none | MCP server: status, tree, logs, eval, playtest, test | `umbilical mcp` (done in phase 3) |
| Editor | separate `rojo sourcemap --watch` | `serve` keeps `sourcemap.json` current, no second process | phase 4 |
| Platforms | Windows, macOS, Linux | Windows x64, macOS arm64 (Linux not targeted) | release matrix (phase 5) |
| Plugin | manual connect, accept prompt | connects alone, no prompts, matching version installed by the server | phase 7 |

The one count where Rojo stays ahead is Linux desktop and Intel Macs, by choice.

## Phases
Size: S (days), M (one to two weeks), L (more). Who: P = planner (Claude Opus, designs and verifies), E = executor
(Gemini, mechanical tasks from the planner, reviewed and mutation-tested before merge).

### Phase 4. Every Rojo project (M; P designs, E implements per file type) -> v0.3 (done 2026-12-02)
- File types: `.json` modules, `.model.json(c)`, `.rbxm`/`.rbxmx` inside the tree, `.csv` localization tables,
  `.toml`, `.yaml`, `init.csv`.
- Project features: `syncRules`, references (`$id`, `Rojo_Target_*` attributes to Ref properties), every value
  type Rojo resolves (Faces, Axes, Ray, Region3, OptionalCFrame, SharedString, MaterialColors, UniqueId, ...).
- Commands: `serve` of model and plugin projects, `build --plugin`, `build --watch`, `sourcemap --watch`, and
  `serve` writing `sourcemap.json` on every change.
- Gate: a corpus of 8 open-source Rojo projects pinned by commit (a game, Wally libraries, a plugin, a large
  monorepo, a UI-heavy project, one with `.rbxm` assets, one with `syncRules`, one with references): builds
  byte-identical to Rojo 7.7.1, sourcemaps identical, `tests/serve.luau` passes on each. Mutation per file type.

### Phase 5. macOS on Apple Silicon (M; P) -> v0.4
- Platform layer in `src/lib/platform.luau`: paths, Studio location (`/Applications/RobloxStudio.app`), plugin
  folder, `ClientAppSettings.json`, cache folder (`~/Library/Caches/Umbilical`), process handling.
- macOS watcher: a small FSEvents helper built in CI (arm64, signed ad hoc), embedded in the macOS build like the
  C# watcher on Windows; same event lines, same tests.
- Studio CLI on macOS (`--task RunScript`), hidden mode without stealing focus (`open -g`), throttle flags.
- Release matrix: `umbilical-X.Y.Z-windows-x86_64.zip` and `umbilical-X.Y.Z-macos-aarch64.zip`; CI on
  `windows-latest` and `macos-14` (arm64) runs the full check, parity and serve tests on both.
- Gate: CI matrix green; `rokit install` on a Mac; `tests/studio.luau` on a real Mac (see open question).

### Phase 6. Speed at any size (M; P) -> v0.5
- Incremental snapshot: map each watcher event to the instances whose relevant paths it touches, rebuild only
  those subtrees, diff only them. Parallel file reads for the first snapshot.
- `tests/bench.luau`: build, sourcemap, first sync and change latency for Subframe, the corpus and a generated
  5,000-file project, against Rojo; results written to `docs/bench.md` and the README.
- Gate: change-to-patch p95 under 100 ms at 5,000 files; build and sourcemap equal to or faster than Rojo on
  every corpus project (if Lune's start-up of about 47 ms keeps a small project slower, that is documented).

### Phase 7. One tool instead of the toolchain (L; P designs, E builds parts) -> v0.6
- `umbilical run <script>`: Lune's runtime with Lune's `require` semantics (relative paths, `.luaurc` aliases,
  `init.luau`, `@lune/*`, `@self`), `.lune/` lookup. The spike already ran a two-file script (0.9 ms).
- Tool manager: `[tools]` in `umbilical.toml`, `umbilical.lock` with URL and sha256 per platform, shared cache,
  HTTPS and hash check, optional GitHub token; `umbilical tool add/run/list`; import from `rokit.toml`,
  `aftman.toml`, `foreman.toml`.
- `umbilical fmt`, `lint`, `types` (luau-lsp with pinned Roblox definitions and Umbilical's own sourcemap),
  `check` (all, one report, `--json`). Blink runs inside Umbilical (`umbilical blink`), as it is Luau.
- Install and update: a one-line installer for Windows (PowerShell) and macOS (shell), `umbilical self update`;
  `serve` installs the plugin that matches its own version, so plugin and server never disagree.
- Gate: Subframe with Umbilical as its only installed tool: `umbilical run check`, `umbilical run test`, release
  build and CI green; downloads measured against today's 83.4 MB and 7 tools.

### Phase 8. Studio to files, live (L; P) -> v0.7
- Opt-in per project node (`"$sync": "both"`): instances created or edited in Studio under that node are written
  back as `.model.json`/`.rbxm` (models, maps, UI), scripts as `.luau` when enabled. The plugin watches changes
  (ChangeHistoryService waypoints), sends them on the same WebSocket, the server writes files and ignores the
  watcher events it caused.
- Conflicts: a file changed on disk and in Studio since the last agreed revision is never overwritten; both stay,
  the conflict shows in the plugin, `/status` and MCP.
- Gate: round-trip tests in a hidden Studio (edit in Studio -> file -> rebuild gives the same instance; edit file ->
  Studio), a randomized churn test from both sides with zero lost edits, `git status` clean after a round trip.

### Phase 9. 1.0: polish and proof (M; P + E) -> v1.0
- `umbilical init` (game, library, plugin templates with CI, configs, AGENTS.md) and `umbilical migrate` (from a
  Rojo + Rokit setup in one command).
- Plugin: sync history, conflicts, per-place status, error details; same quality in Dark and Light.
- Reliability: a 24 h soak of `serve` under random file churn and branch switches on both platforms, zero drift;
  error messages reviewed (each says what to do).
- Docs: README with the scoreboard, a migration guide, a page per command; the corpus as the public proof.
- Gate: the scoreboard filled with measured numbers, every row at or past its target.

## Order and why
4 first: without it most Rojo projects stop at their first `.model.json`. 5 next, before more code is written, so
every later feature is built and tested on both platforms from day one. 6 before 7 and 8 because both lean on the
incremental snapshot. 8 after 7 because two-way sync needs the matching plugin and server guaranteed by 7.

## Open question
Studio cannot run on CI runners (it needs a logged-in Roblox account). The macOS Studio test (phases 5, 8 and 9)
needs a Mac with Studio: the user's own, or a rented Apple Silicon Mac as a self-hosted runner.
