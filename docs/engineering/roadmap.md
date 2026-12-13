# Roadmap to 1.0: better than Rojo on every count

See the [adoption plan](adoption.md) for the proposed delivery order after 0.6, UX decisions and pilot gates.

Status: proposed 2026-12-08, replacing the plan of 2026-12-02 (phases 4 to 9). Phases 1 to 5 are done (v0.4.0);
v0.5.0 (2026-12-08) syncs published places after Enable Sync. This plan covers phases 6 to 11, up to 1.0.

Each phase ends with a gate that is measured, not argued, and a release. Size: S (days), M (one to two weeks), L
(more). Who: P = planner (Claude Opus, designs and verifies), E = executor (Gemini, mechanical tasks from the planner,
reviewed and mutation-tested before merge).

## 1. What changed since the last plan

Rojo is no longer the only thing to beat. In 2026 Roblox shipped its own pieces of the same workflow:

| Roblox feature (state, date) | What it does | What it leaves open |
|---|---|---|
| **Studio Script Sync** (full release 2026-06-17) | Two-way sync of `Script`, `LocalScript`, `ModuleScript` and `Folder` between Studio and a folder; per-tree "Sync to…", resumes on reopen, a Keep Studio / Keep Disk conflict dialog, Team Create indicators; up to 10,000 scripts per tree and 128 trees | Only scripts and folders: no UI, models, maps, properties or attributes; nothing under a non-Folder ancestor (no scripts in GUIs); one name refused blocks a whole folder; no project mapping (Wally packages), no sourcemap, no build, no CI; conflict choice is all or nothing |
| **Studio MCP server** (built in, stdio, 30 tools) | `execute_luau` (Edit, Client, Server), `script_read`/`multi_edit`/`script_grep`, `search_game_tree`, `inspect_instance`, `start_stop_play`, `get_console_output`, `screen_capture`, keyboard/mouse/character input, asset generation and insertion, `save_place` | Not project-aware: knows instances, not files; no build, sourcemap, lint, types or test report; needs an open Studio, so nothing on CI or Linux |
| **Open Cloud Luau Execution** (stable; tasks of up to 5 minutes, 10 at once per place) | Runs Luau against a place version on Roblox's servers, with logs | No physics, scripts do not run by themselves, one fresh server per task: fine for unit tests, not for play tests |
| **Open Cloud Place Publishing and Assets APIs** | Upload a place version, upload images, audio and meshes with an API key | Rojo still uploads with a cookie (`rojo upload`, broken for places: rojo#926, #931, #1141) |

Roblox's own guide ("Compare file-based workflows") now presents Script Sync for small teams and Rojo for "partially
and fully managed" projects. That is the place Umbilical takes: **the whole game as files, with build, sync, test and
publish in one tool, for people and for agents, on every operating system.**

What follows from it:
- **Do not compete with Script Sync on scripts alone.** Win where it stops: every instance class, project mapping,
  Rojo projects unchanged, sourcemap and types, CI, publishing. Import from a Script Sync folder; warn when both
  sync the same instance.
- **Do not duplicate the official MCP.** Its tools act on an open Studio (screenshots, input, asset generation).
  Umbilical's MCP is the project side: files to instances, build, checks, tests (local, hidden or cloud), sync
  acknowledgement, errors mapped to `file:line`. Both servers can run side by side; the docs show how.
- **Linux matters now.** Not for Studio (it runs there only under Wine), but for CI, WSL, dev containers and
  Codespaces, and for Studio under Vinegar. Cloud tests give Linux and CI a test path without Studio.

## 2. The scoreboard (what "better" means)

`tests/bench.luau` and the gates below fill it; the README shows the latest numbers.

| Count | Rojo 7.7.1 | Roblox Script Sync + Studio MCP | Umbilical 1.0 target | Measured by |
|---|---|---|---|---|
| Project compatibility | reference | none (no project files) | every Rojo project, same bytes | corpus parity gate (done) |
| Build and sourcemap time | reference | n/a | equal or faster on every corpus project | `tests/bench.luau` |
| Change to Studio latency | HTTP long-poll | file watcher in Studio | p95 under 100 ms at 5,000 files (done: 75 ms) | bench + Studio test |
| What syncs | every class, one way live | scripts and folders, two way | every class, two way where enabled | round-trip tests (phase 9) |
| Sync you can trust | no acknowledgement; open crash reports (rojo#1338, #1305, #1309, #1324, #1346) | conflict dialog, all or nothing | every revision acknowledged, deletions previewed and recoverable, per-item conflicts, 24 h soak with zero drift | soak + Rojo bug suite |
| Platforms | 6 (Windows, macOS, Linux; x64 and arm64) | Windows, macOS (Studio only) | the same 6 as Rojo | release matrix (phase 6) |
| Tests | none | play tests by an agent through MCP | open, hidden or cloud Studio, JSON report, on CI and Linux | `umbilical test` (phase 7 adds cloud) |
| Publish and assets | cookie upload, broken for places | Studio's publish dialog | Open Cloud publish, asset pipeline with cache | phase 7 |
| AI agents | none | 30 Studio-side tools | project-side tools, structured diagnostics, works without Studio | phase 10 |
| Tools to install | Rojo + Rokit + Lune + StyLua + Selene + luau-lsp + ... | Studio + editor + LSP companion plugin | Umbilical only | Subframe with one tool (phase 8) |
| Editor | `rojo sourcemap --watch` | LSP companion plugin | `serve` writes the sourcemap (done); VS Code extension | phase 10 |

## 3. What people ask Rojo for, and what we do with it

Source: Rojo's open issues sorted by reactions (2026-12-08), the Script Sync release thread, and the DevForum threads
on Argon and Azul (two-way sync alternatives). "Already" means Umbilical does it today.

| Request (Rojo issue) | Verdict | Where |
|---|---|---|
| Two-way sync (#164, the most wanted by far; also #1273, #1229 syncback `--watch`) | Yes, live, per project node, every class | Phase 9 |
| Never destroy what the project does not know: `$ignoreUnknownDescendants` (#919), partition-level ignore (#33), "ignoreUnknownInstances is destructive" (#716), folder scripts wipe Studio children (#1354), deletes `CurrentCamera` (#981) | Yes: protect rules, a preview before the first destructive sync, every deletion recoverable | Phase 9 |
| Source of truth per class (#1301), syncback `ignoreClasses` (#1299) | Yes, as two-way rules | Phase 9 |
| Several people in Team Create (#1075), MeshParts corrupted in Team Create (#1259) | Yes, each developer syncs own subtrees; collaborators' edits are detected | Phase 9 |
| Update a place without nuking it (#287), patch an existing file (#1007), export (#208) | Yes: `build --into`, and `import` from a place | Phases 7, 9 |
| Upload with Open Cloud, not cookies (#1141, #926, #931, #983, #1263 assets) | Yes: `umbilical publish`, asset pipeline | Phase 7 |
| Linux and ARM builds; WSL changes not seen (#1019); Codespaces (#1373); mise (#1298); installers (#676) | Yes | Phases 6, 8 |
| Crashes and silent stops in `serve` (#1338, #1305, #1309, #1300, #1324, #1346, #1377, #1136 at 10,000+ instances) | Already far fewer; proven by the Rojo bug suite and soak | Phases 6, 11 |
| Live sync bugs: `PrimaryPart` (#1292), removed property keeps its value (#1332), TweenInfo attributes (#1336), InstanceHandle attributes (#1357), `Color3uint8` (#1356), BOM in JSON (#1307), `.model.jsonc` (#1235), `R$` sign (#1318), ExpandedTerrain lost (#1347), StyleRule crash (#1219), tags in meta files (#1017), `Mass` 0 (#1312) | Yes: each one becomes a test in the Rojo bug suite | Phase 6 |
| Map Studio errors to files (#1277) | Yes: `file:line` in logs, MCP and the editor | Phase 10 |
| `servePlaceIds` by GameId (#975), disconnect when the PlaceId changes (#1308) | Yes (small) | Phase 7 |
| Profiles (#160), project inheritance (#1160, #450) | Yes, as environments and places in `umbilical.toml` | Phase 7 |
| `rojo open` (#305) | Yes: `umbilical open` builds and opens the place in Studio | Phase 8 |
| `init` that mirrors the services (#995), cookbook and tutorials (#166, #812) | Yes: templates and docs | Phase 11 |
| `RunContext` in the sourcemap (#1317) | Yes (small; an extra field luau-lsp ignores) | Phase 8 |
| User plugins, transformers (#55, #1099) | Later: Luau middlewares from the project, after 1.0 (they run project code; the asset pipeline covers the main use) | After 1.0 |
| Hot reload of modules (#559), debugger and breakpoints (#1279) | Research only: depends on what Studio lets a plugin do; no promise | Phase 10 (spike) |
| VS Code extension (#1313) | Yes | Phase 10 |
| Several `$path` per node (#460, #1047), `init.rbxm` (#565), several top-level instances in a model (#171, #172), YAML/TOML project files (#1360), renaming `default.project.json` (#1323), project from stdin (#626) | No: each one would make a project that Rojo, luau-lsp and other tools cannot read. Extras go in `umbilical.toml`, never in `*.project.json` | — |
| Strip `Rojo_Target_*` attributes (#971), ZSTD in builds (#1026) | No for now: they break byte parity with Rojo; maybe as an opt-in flag later | — |
| Split and stabilize Rojo's library (#233, #508, #1001) | No: Umbilical's interface is its CLI, its JSON output and its MCP tools | — |
| Respect Roblox's blocked ports (#487) | No (Rojo said the same): the plugin only talks to 127.0.0.1 | — |

Requests in the Script Sync thread that Umbilical already answers: scripts under GUIs and any other class, a
project mapping for Wally packages, a sourcemap without a companion plugin, a whole project in one step. Its other
requests (per-file conflict choice, one invalid name not blocking a folder) are phase 9 rules.

## 4. Rules for every phase
- **Compatibility first.** A Rojo project works unchanged and builds the same bytes. Anything Rojo lacks is
  configured in `umbilical.toml`, never in `*.project.json`.
- **Every feature has a CLI command, `--json` output and an MCP tool** in the same change, so agents get it on day
  one.
- **Every feature runs on every platform** from the phase that adds it (CI matrix from phase 6).
- **Safe by default** in places with real work: published places, Team Create, `publish` to production.
- **Every phase ends with a release**, a `docs/phaseN.md` with what was measured, and the README scoreboard updated.

## 5. Phases

### Phase 6. Every platform, no crashes (M; P designs, E ports) -> v0.6
- **Release matrix like Rojo's:** `windows-x86_64`, `windows-aarch64`, `macos-aarch64`, `macos-x86_64`,
  `linux-x86_64`, `linux-aarch64` (Lune 0.11.2 ships all six). Native helper: Zig cross-compiles Windows arm64 and
  Linux (inotify watcher: recursive watches added as folders appear, overflow triggers a rescan, `doctor` reports a
  low `max_user_watches`); Swift builds a universal macOS binary.
- **Polling watcher fallback**, chosen automatically where events do not arrive: WSL on `/mnt/c` (rojo#1019),
  network drives, Docker bind mounts; `doctor` says which one is in use.
- **Linux desktop:** `plugin install` finds Studio's plugin folder inside Vinegar's and Wine's prefixes; the plugin
  reaches 127.0.0.1 there because Wine shares the host network (to verify). `test --hidden` is not offered on Linux;
  `test --cloud` (phase 7) is the Linux test path.
- **WSL, dev containers, Codespaces:** the Linux build inside WSL with Studio on Windows (port forwarding,
  `plugin install` into the Windows profile); a dev container recipe; Codespaces through VS Code's port forwarding
  to the local 127.0.0.1. The server still binds only 127.0.0.1.
- **Rojo bug suite** (`tests/rojobugs.luau`): each open Rojo bug from section 3 that applies to Umbilical, reproduced as
  a test of build, serve or the plugin; it runs in `check`. Plus file system faults: a file deleted mid-snapshot, a
  folder renamed by case only, symlinks (rojo#278, #392), BOM, emoji and `R$` in names, a 50,000-instance project.
- **No crash on input:** every file system and decode error becomes a diagnostic that names the file and what to do;
  `serve` keeps running and reports it in `/status`, the plugin and MCP.
- Gate: CI green on all six targets (check without Studio, parity, serve, watch tests); `rokit install` on each;
  the Rojo bug suite green; a one-hour churn run with zero crashes on Windows, macOS and Linux. There is no
  hardware besides a Windows x64 PC (2026-12-08): the other five targets are tested only on CI and stay
  experimental until someone runs them with Studio (Vinegar, WSL). Log: [phase 6](phase6.md).

### Phase 7. Roblox cloud: publish, test, assets (M to L; P) -> v0.7
- **Credentials:** `umbilical login` stores an Open Cloud API key in the OS keychain (Windows Credential Manager,
  macOS Keychain, Linux Secret Service); CI uses an environment variable. `doctor` checks the key's scopes. OAuth 2.0
  later, if Roblox's flow fits a CLI.
- **Places and environments in `umbilical.toml`:** each place has a project file, a universe and place id per
  environment (`dev`, `staging`, `prod`), and can extend a shared base (rojo#160, #1160, #450). `servePlaceIds` may
  name a universe (rojo#975); the plugin disconnects when the PlaceId changes (rojo#1308).
- **`umbilical publish [--env prod]`:** builds and uploads through the Place Publishing API, saved or published;
  production asks for confirmation (and `--yes` on CI).
- **`umbilical test --cloud`:** build, upload as a new saved version of a test place, run the test script as a Luau
  Execution task against that version (several tasks in parallel), stream logs, write the same JSON report as local
  tests. Documented limits: 5 minutes, no physics, scripts do not start by themselves. This is how Linux, WSL and CI
  run tests without Studio.
- **Asset pipeline** (replaces Tarmac): images, audio and meshes in an assets folder are uploaded through the Assets
  API once per content hash (a lock file records the ids), and a generated, typed `Assets` module maps names to ids;
  local runs can use the files before they are uploaded.
- **`build --into <place>`:** applies the project onto an existing place file and keeps everything else (rojo#287,
  #1007), with the protect rules of phase 9 when they exist.
- Gate: Subframe's tests pass with `test --cloud` on an Ubuntu CI runner; a publish to a test universe from CI;
  the second asset run uploads nothing; `build --into` keeps a place's unmanaged instances (round-trip test).

### Phase 8. One tool instead of the toolchain (L; P designs, E builds parts) -> v0.8
- `umbilical run <script>`: Lune's runtime with Lune's `require` (relative paths, `.luaurc` aliases, `init.luau`,
  `@lune/*`, `@self`), `.lune/` lookup.
- Tool manager: `[tools]` in `umbilical.toml`, a lock file with URL and sha256 per platform, a shared cache, hash
  check; `umbilical tool add/run/list`; import from `rokit.toml`, `aftman.toml`, `foreman.toml`. Package managers
  (Wally, pesde) run through it, with package types generated for luau-lsp.
- `umbilical fmt`, `lint`, `types` (luau-lsp with pinned Roblox definitions and Umbilical's sourcemap, `RunContext`
  included: rojo#1317), `check` (all of them, one report, `--json`).
- Install and update: one-line installers (PowerShell, shell), a mise/aqua registry entry (rojo#1298), `umbilical
  self update`; `serve` installs the plugin that matches its own version, so plugin and server never disagree.
- `umbilical open`: build and open the place in Studio (rojo#305).
- Gate: Subframe with Umbilical as its only tool on Windows, macOS and Linux: `umbilical run check`, tests, release
  build and CI green; downloads and install time measured against today's 7 tools.

### Phase 9. Studio to files, safely (L; P) -> v0.9
- **Two-way per node** (`umbilical.toml`, e.g. a path set to `both`): instances created or edited in Studio under it
  are written back as `.model.json`, `.rbxm` or `.luau` (models, maps, UI, scripts). The plugin records changes by
  ChangeHistoryService waypoint and sends them on the same WebSocket; the server writes the files and ignores the
  watcher events it caused. Output is deterministic (rojo#1245): the same instance always gives the same bytes.
- **Rules:** source of truth per path or class (rojo#1301), classes never written back (rojo#1299), protect rules
  that keep unknown descendants (rojo#919, #33, #716, #1354, #981).
- **Nothing lost:** the first sync into a place that already has content shows a preview of what will be added,
  changed and removed, with Keep Studio or Keep Files per item (Script Sync only offers all or nothing); every
  instance a sync removes is saved under `.umbilical/trash/` as `.rbxm` and stays undoable in Studio. A file
  changed on disk and in Studio since the last agreed revision is a conflict, never an overwrite; it shows in the
  plugin, `/status` and MCP. An invalid name skips that instance and reports it; it does not block its siblings.
- **Models with every property:** a model file whose instances the wire cannot describe (TweenInfo and
  InstanceHandle attributes, rojo#1336, #1357; mesh and physics data) goes to the plugin as rbxm bytes and is
  inserted with `SerializationService:DeserializeInstancesAsync` (to verify in Studio). It is also the fast path
  for large maps (rojo#1136: 2.7 s for 10,000 parts through the property-by-property wire today).
- **Import and interop:** `umbilical import` turns a place file or a Script Sync folder into a project (the
  migration path for teams that start with Script Sync); `serve` warns when Studio's Script Sync manages instances
  that the project also maps.
- **Team Create:** each developer serves own subtrees; edits by collaborators inside a synced subtree are shown
  and become files only on the developer who owns that node.
- Gate: round-trip tests in a hidden Studio (Studio edit -> file -> rebuild gives the same instance; file -> Studio);
  a randomized churn test from both sides with zero lost edits; `git status` clean after a round trip; the
  preview and the trash tested on a place with unmanaged content.

### Phase 10. Agents and editors (M to L; P) -> v0.10
- **MCP, project side:** resources (tree, sourcemap, logs, last test report, diagnostics); tools for
  file-to-instance lookup, waiting for the sync acknowledgement of an edit, `check` with structured diagnostics,
  build, tests (local, hidden, cloud), publish (only with a human confirmation). Errors and stack traces from Studio
  are mapped to `file:line` (rojo#1277) in logs, MCP and the editor.
- **Next to Roblox's MCP:** `doctor` and `mcp` detect whether Studio's own MCP server is enabled and the docs show
  both configured together; Umbilical does not re-implement screenshots, input or asset generation.
- **Safety tiers:** `eval` and writes are refused in published places unless sync was enabled there; a read-only
  mode for review agents.
- **Many agents at once:** each git worktree gets its own port and, for tests, its own hidden Studio, with no setup.
- **VS Code extension** (rojo#1313): status bar, start and stop `serve`, Output with clickable `file:line`, a Test
  Explorer for local and cloud tests, the instance tree, luau-lsp configured from the sourcemap.
- **Spikes, no promise:** hot reload of modules during a play test (rojo#559); breakpoints set in the editor
  reaching Studio's debugger (rojo#1279). Each ends with a yes or no in `docs/phase10.md`.
- Gate: a fixed set of agent tasks (fix a failing test, add a feature with a test, rename a module used in ten
  places) solved by an agent with Umbilical's MCP; the time from an agent's file edit to a test result measured
  locally and in the cloud; the extension published.

### Phase 11. 1.0: proof and polish (M; P + E) -> v1.0
- `umbilical init` with templates (game laid out like Studio's services: rojo#995; library; plugin; multi-place
  universe), each with CI, configs and AGENTS.md; `umbilical migrate` from Rojo + Rokit, from Argon and from Script
  Sync.
- Reliability: a 24-hour soak of `serve` with random file churn and branch switches on Windows, macOS and Linux,
  zero drift; every error message says what to do.
- Docs: a site with a page per command, a migration guide, a cookbook (rojo#166, #812); the corpus and the Rojo
  bug suite as the public proof.
- Gate: every scoreboard row measured and at or past its target.

## 6. Order and why
6 first: every later feature is built and tested on all six targets from its first day, and the bug suite and the
crash work protect everything after. 7 next because cloud tests are what makes Linux and CI complete, and publish
and assets fix Rojo's most broken command. 8 before 9 because two-way sync needs the matching plugin and server that
8 guarantees. 10 after 9 because its tools expose what 7 to 9 build (cloud tests, conflicts, the trash); the rule
in section 4 already gives agents each feature as it lands. 11 proves the whole.

## 7. Risks and open questions
- **Roblox may grow Script Sync** into instances and project mapping. Umbilical's answer is to be the layer around
  it (Rojo projects, CI, cloud, agents) and to import from it, not to race it on scripts.
- **Linux desktop depends on Wine.** Vinegar and similar launchers change often; Linux support means the CLI first,
  and Studio under Wine on a best-effort basis.
- **Open Cloud limits** (5-minute tasks, no physics) mean cloud tests do not replace play tests; the docs say which
  test goes where.
- **Real hardware:** macOS has never run with Studio (the open question of phase 5), and the Linux desktop gate
  needs a Linux machine. Both need the user's machines or rented runners.
- **Scope:** phases 7, 9 and 10 are large. If time is short, the order of value is: phase 6, the cloud tests and
  publish of phase 7, the safety parts of phase 9 (preview, trash, protect rules), then the rest.
