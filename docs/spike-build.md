# Spike: Build & Sourcemap Parity (`spike/build`)

## Verdict

**Parity achieved** for the Subframe project (`default.project.json` and `model.project.json`) using Lune 0.11.1 (`@lune/roblox`, `@lune/fs`, `@lune/serde`) compared against Rojo 7.7.1.

## What Was Built

- `spike/build/build.luau` — `--!strict` Luau builder supporting Rojo's project subset (`name`, `tree`, `$className`, `$path` to directories/files, `$properties` via `roblox.getReflectionDatabase()`, `DataModel` services via `game:GetService`, `Script` with `RunContext.Legacy`, `LocalScript`, `ModuleScript`, implicit `StarterPlayerScripts`/`StarterCharacterScripts`, and `--sourcemap` output matching `rojo sourcemap --include-non-scripts`).
- `spike/build/compare.luau` — recursive `.rbxl`/`.rbxm` comparator checking `ClassName`, child names, `LuaSourceContainer.Source`, `Script.RunContext`, and all Subframe `$properties`.
- `spike/build/compare-sourcemap.luau` — structural JSON sourcemap comparator checking `name`, `className`, `filePaths`, and `children` recursively (ignoring array/key order).

## Commands Run (from repository root)

```powershell
rojo build C:\Users\arthu\Documents\Projects\subframe\default.project.json -o build\rojo.rbxl
rojo sourcemap C:\Users\arthu\Documents\Projects\subframe\default.project.json -o build\rojo-sourcemap.json --include-non-scripts
lune run spike/build/build.luau C:\Users\arthu\Documents\Projects\subframe\default.project.json build\lune.rbxl --sourcemap build\lune-sourcemap.json
lune run spike/build/compare.luau build\rojo.rbxl build\lune.rbxl
lune run spike/build/compare-sourcemap.luau build\rojo-sourcemap.json build\lune-sourcemap.json

rojo build C:\Users\arthu\Documents\Projects\subframe\model.project.json -o build\rojo.rbxm
rojo sourcemap C:\Users\arthu\Documents\Projects\subframe\model.project.json -o build\rojo-model-sourcemap.json --include-non-scripts
lune run spike/build/build.luau C:\Users\arthu\Documents\Projects\subframe\model.project.json build\lune.rbxm --sourcemap build\lune-model-sourcemap.json
lune run spike/build/compare.luau build\rojo.rbxm build\lune.rbxm
lune run spike/build/compare-sourcemap.luau build\rojo-model-sourcemap.json build\lune-model-sourcemap.json
```

## Results

| Check | Result |
| --- | --- |
| Place (`default.project.json`) | `IDENTICAL 112 instances` |
| Place sourcemap (`default.project.json`) | `IDENTICAL 112 nodes` |
| Model (`model.project.json`) | `IDENTICAL 63 instances` |
| Model sourcemap (`model.project.json`) | `IDENTICAL 63 nodes` |

## Timings & Output Sizes

Measured from repository root via `os.clock()` around `process.exec` (5 runs after 1 warmup, including Rokit shim & process startup):

| Operation | Median | Min | Max | Output Size |
| --- | ---: | ---: | ---: | ---: |
| `rojo build` (`default.project.json`) | 106.6 ms | 106.3 ms | 108.1 ms | 214,794 bytes |
| `rojo sourcemap --include-non-scripts` (`default`) | 114.1 ms | 109.1 ms | 137.7 ms | 9,399 bytes |
| `lune run spike/build/build.luau` + `--sourcemap` (`default`) | 95.2 ms | 92.3 ms | 96.5 ms | 214,747 bytes + 9,399 bytes |
| `lune run spike/build/build.luau` (no sourcemap, `default`) | 95.8 ms | 94.8 ms | 98.6 ms | 214,747 bytes |
| `rojo build` (`model.project.json`) | 94.2 ms | 93.1 ms | 94.9 ms | 142,572 bytes |
| `lune run spike/build/build.luau` (`model.project.json`) | 81.8 ms | 79.1 ms | 83.3 ms | 142,572 bytes |
| `lune run spike/build/build.luau` + `--sourcemap` (`model`) | 83.7 ms | 81.2 ms | 85.5 ms | 142,572 bytes + 5,225 bytes |
| `rojo sourcemap` (`model.project.json`) | — | — | — | 5,225 bytes |

(`lune.rbxl` is 47 bytes smaller than `rojo.rbxl` because Rojo sets `Workspace.NeedsPivotMigration = false`; all deserialized instances and readable reflection properties match with 0 differences.)

## Limitations & Findings

- **`BasePart.Position` in `.rbxl`/`.rbxm` binary format**: `BasePart.Position` is marked `NotReplicated, Hidden` with no default value in Roblox's reflection database. Both Rojo 7.7.1 and Lune 0.11.1 (`rbx_binary`) omit `Position` when writing binary `.rbxl`/`.rbxm` files, leaving `CFrame` at identity unless `CFrame` is explicitly set (XML `.rbxlx` preserves `<Vector3 name="Position">`). Reading `part.Position` after `roblox.deserializePlace` fails on both `rojo.rbxl` and `lune.rbxl` with `Failed to get property 'Position' - missing default value`; `compare.luau` uses `pcall` and verifies both files match on readability and value.
- **Lune `--!strict` typedefs**: `~/.lune/.typedefs/0.11.1/roblox.luau` lacks type exports for `roblox.Vector3`, `roblox.Color3`, `roblox.Enum`, and dynamic property indexing on `Instance`, requiring a `:: any` cast at the reflection boundary.
- **Scope**: Tested only on the Rojo subset used by Subframe; `init.luau`, `.meta.json`, `.lua`, `$ignoreUnknownInstances`, and `CFrame` property conversion were not needed and are not implemented in this spike.
