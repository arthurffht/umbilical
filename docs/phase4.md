# Phase 4: every Rojo project (-> v0.3)

Goal and gate: `docs/roadmap.md`, phase 4. This file is the working plan and the log of results.

## Gates
1. **Rojo's own build tests.** `lune run tests/parity.luau` builds every project of Rojo 7.7.1's
   `rojo-test/build-tests` (47 projects, cloned into `build/rojo-src`) with both tools: same bytes for binary files,
   same instance tree for XML, same sourcemaps (3 modes). Cases Umbilical does not pass yet are listed in `PENDING`
   and reported as `todo`; `--strict` fails on them. Phase 4 empties `PENDING`.
   Baseline (2026-12-02): 32 of 47 pass; pending: attributes (4 bytes of `AttributesSerialize`), csv (4), json (1),
   json model (2), rbxm/rbxmx (4), syncRules (3).
2. **Our own fixtures** for what the build tests do not cover: `.toml`, `.yaml`, references, every value type.
3. **Corpus.** 8 open-source Rojo projects pinned by commit in `tests/corpus.json` and fetched into `build/corpus/`
   by `tests/lib/corpus.luau`. Run with `lune run tests/parity.luau --corpus` (or `lune run scripts/check.luau --corpus`;
   use `--only corpus-<name>` to run a single project): same bytes, same XML trees, same sourcemaps, with failing
   projects tracked in `CORPUS_PENDING` (and later a `tests/serve.luau`-style mirror on each).
4. **Mutation per file type**: the planner breaks each middleware on purpose and the gate must fail.

## Design
- File middlewares live in `src/lib/middleware/<name>.luau` and are registered by Rojo's middleware name in the
  `MIDDLEWARE` table of `src/lib/snapshot.luau` (`Json`, `JsonModel`, `Toml`, `Csv`, `Rbxm`, `Rbxmx`, `Yaml`).
  Shared types and helpers (snapshot type, context, meta files, `readSource`) are in `src/lib/middleware/common.luau`.
  Each middleware follows the matching file in Rojo's `src/snapshot_middleware/` line by line.
- `.json`, `.toml`, `.yaml` become a ModuleScript whose `Source` is the Luau literal Rojo's `lua_ast.rs` prints.
- Model files (`.rbxm`, `.rbxmx`) keep the instances Lune read, so a build writes exactly the properties the file
  had; serve and sourcemap see them as ordinary snapshot nodes.
- References: `$id` / `id` and `Rojo_Id` name an instance, `Rojo_Target_<Prop>` and `Ref` values point at one;
  resolved after the whole tree exists, as Rojo does.
- `syncRules` join the context of the project that declares them, before the default rules.

## Work items
| # | Item | Who | Status |
|---|---|---|---|
| 1 | Parity harness over Rojo's build tests, middleware split | P | done |
| 2 | `.json`, `.toml`, `.yaml` (lua_ast), `.csv` and `init.csv` | E | |
| 3 | `.model.json(c)` and the remaining value types | E | |
| 4 | `.rbxm`, `.rbxmx` in the tree (build, sourcemap, serve) | E | |
| 5 | `syncRules` | E | |
| 6 | `AttributesSerialize` byte difference | E | |
| 7 | Commands: `build --watch`, `build --plugin`, `sourcemap --watch`, serve writes `sourcemap.json`, serve of model projects | E | |
| 8 | Corpus: pick 8 projects, `tests/corpus.luau` | E (research), P | |
| 9 | References (`$id`, `Rojo_Target_*`, `Ref`) | E | after 3, 4 |
| 10 | Mutation per file type, review, docs, v0.3.0 | P | |
