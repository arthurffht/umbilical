# Umbilical: instructions for coding agents

Umbilical is a sync, build, test and MCP bridge between files, AI agents and Roblox Studio, written in Luau for the
Lune runtime (see [README.md](README.md)). It replaces Rojo for [Subframe](https://github.com/arthurffht/subframe).

## Status

v0.7.0 was released on 2026-12-13. See the [engineering history](docs/engineering/history.md) for phases 1 to 6.
Next, the [adoption plan](docs/engineering/adoption.md) prioritizes the sample workflow, onboarding, sync preview
and pairing. The [roadmap](docs/engineering/roadmap.md) covers cloud staging, toolchain integration, two-way
sync, agent and editor workflows, and the 1.0 release.

## Working with the user

- Use the contributor's configured Git identity. Keep credit for human co-authors. Do not add AI tools as
  authors or co-authors. Describe material AI assistance and human verification in the PR when relevant.
- Talk to the user in Brazilian Portuguese. Code, comments, docs and commit messages are in English.
- Act directly. Ask first only before something hard to undo or visible to others: publishing a release, making the
  repository public, deleting things you did not create, changing the Subframe repository beyond the phase 2 switch.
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
  build, sourcemap and serve share), `tests/` (unit, Rojo parity, fixtures), `scripts/` (`check`, `exe`, `icons`)
  and `plugin/` (Studio plugin, Roblox Luau, type-checked against definitions pinned in `scripts/check.luau`).
  The native helper `umbilical-native` handles file watching, link resolution, hidden Studio and opening files.
  Its source is in `native/` (Zig on Windows and Linux, Swift on macOS). `scripts/native.luau` builds and embeds it
  for `check` and `exe`, and `src/lib/native.luau` locates it. Zig is cached in `%LOCALAPPDATA%\Umbilical\tools`.
  Lune 0.11 type definitions are in `~/.lune/.typedefs/0.11.1/`.
- Before committing: `lune run scripts/check.luau` (StyLua, `luau-lsp analyze`, unit tests, parity with Rojo; add
  `--exe` to also build and test `build/umbilical.exe`).
- Run from the repository root: `lune run <script>`; Rokit provides `lune`, `stylua`, `darklua`, `luau-lsp` and
  (for the parity gate) `rojo`. Rojo 7.7.1's source (https://github.com/rojo-rbx/rojo/tree/v7.7.1): read it to match its
  behaviour exactly.
- Platforms: Windows 10/11 x64 and macOS 13+ on Apple Silicon (from phase 5); from phase 6, experimental Linux
  (x64, arm64), Windows on Arm and Intel Macs, tested only on CI. Use `127.0.0.1`, never `localhost`.
- Reference project: Subframe at `C:\Users\arthu\Documents\Projects\subframe`. Read it; change it only as authorized above.
  Studio verification without a window: in Subframe, `lune run test [--bench DriveBench]` (hidden Studio through
  its official CLI).
- Read [Facts learned](docs/engineering/facts.md) before touching Studio, Lune or the build.
