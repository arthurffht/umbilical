# Phase 4: every Rojo project (-> v0.3)

Goal and gate: [Roadmap](roadmap.md), phase 4. This file is the working plan and the log of results.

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
| 2 | `.json`, `.toml`, `.yaml` (lua_ast), `.csv` and `init.csv` | E | done |
| 3 | `.model.json(c)` and the remaining value types | E | done (see below) |
| 4 | `.rbxm`, `.rbxmx` in the tree (build, sourcemap, serve) | E | done |
| 5 | `syncRules` | E | done |
| 6 | `AttributesSerialize` byte difference | E | done |
| 7 | Commands: `build --watch`, `build --plugin`, `sourcemap --watch`, serve writes `sourcemap.json`, serve of model projects | E | done (model mount not yet run in Studio) |
| 8 | Corpus: pick 8 projects, `--corpus` in the parity gate | E (research), P | done |
| 9 | References (`$id`, `Rojo_Target_*`, `Ref`) | E | done |
| 10 | Mutation per file type, review, docs, v0.3.0 | P | done (release waits for the user) |

## Results (2026-12-02)
- Rojo build tests: 47 of 47 pass with `--strict` (`PENDING` is empty).
- Corpus: 8 of 8 projects build to the same bytes (binary and XML) and sourcemaps as Rojo, including NevermoreEngine
  (2.6 MB, 2,447 instances), Adonis (84 model files) and roblox-gear (references). Full gate
  `lune run tests/parity.luau --corpus --strict`: 305 checks ok, nothing pending.
- `lune run scripts/check.luau --exe`: CHECK OK (also against `build/umbilical.exe`); `tests/studio.luau`: STUDIO OK,
  including Refs (first sync, a moved target, a forward ref in one patch) and a model project mounted under
  ServerStorage (sync and patches) in a real hidden Studio.
- References follow Rojo: ids from `$id`, `id` in `.model.json` and `.meta.json`, and the `Rojo_Id` attribute; an id
  resolves only when exactly one instance has it; `Rojo_Target_<Prop>` sets the Ref after the whole tree exists and
  both attributes stay in the built file; an unknown id leaves the Ref empty. Serve sends `{ "Ref": "<id>" }`.
- Mutations planted by the planner and caught by the gate: attribute Float32/Int32, sync rule `exclude` and
  suffix, JSON/TOML/YAML key order, number formatting, string escaping, CSV language order (the fixture had to be
  strengthened first), `init.csv`, Ref remapping and NeedsPivotMigration in model files, `Rojo_Target_` resolution,
  the exact-float path for Vector3/CFrame.
- Value types Lune 0.11 cannot write, so Umbilical reports them by name: MaterialColors, SecurityCapabilities,
  NetAssetRef, UniqueId (Lune drops it when serializing), Region3 (no property uses it), Region3int16 (Rojo cannot
  encode it either). `{ "OptionalCFrame": null }` is not distinguished from an empty object.
- Speed is phase 6: NevermoreEngine builds in 2.6 s against Rojo's 1.4 s.
