# Migrate from Rojo

Umbilical reads the same project file, so you can try it without converting
`default.project.json` or removing Rojo from your system.

1. Start from a clean Git checkpoint. Commit or stash any work in progress.
2. [Install Umbilical and its Studio plugin](install.md). From your project
   folder, build to a scratch path and write a sourcemap there as a dry run.

   ```bash
   umbilical build default.project.json -o build/Dev.rbxl
   umbilical sourcemap default.project.json --include-non-scripts -o build/sourcemap.json
   ```

3. Open the built place in Studio to inspect it. Disconnect the Rojo plugin from
   the place and stop `rojo serve` before trying Umbilical live sync.

   ```bash
   umbilical serve default.project.json
   ```

4. Check the Studio panel for **In sync**. `serve` keeps the project's root
   `sourcemap.json` up to date. If Rojo's sourcemap watcher writes to the same
   file, stop that watcher too.

To roll back, stop Umbilical with Ctrl+C or `umbilical stop`. Restart your
usual Rojo commands and reconnect the Rojo plugin to the place. Use your Git
checkpoint to restore any local setup changes you made.

## Rojo compatibility

`umbilical build` and `umbilical sourcemap` match Rojo 7.7.1 byte for byte on
the parity fixtures and projects below.

| Supported | Details |
|---|---|
| Scripts | `.luau`/`.lua`, `.server`, `.client`, `.plugin`, `init.*` folders, `emitLegacyScripts` |
| Data files | `.json`/`.jsonc`, `.toml`, `.yaml`/`.yml` (as ModuleScripts), `.txt` (StringValue), `.csv` and `init.csv` (LocalizationTable) |
| Models | `.model.json`/`.model.jsonc`, `.rbxm`, `.rbxmx` (Ref properties inside them included) |
| Project features | nested projects, `$path` (also optional), `$properties`, `$attributes`, `$ignoreUnknownInstances`, `*.meta.json`, `globIgnorePaths`, `syncRules`, JSONC comments |
| References | `$id`, `id` in `.model.json` and `.meta.json`, `Rojo_Id`, `Rojo_Target_<Property>` |
| Values | Rojo values that Lune 0.11 can write. MaterialColors, SecurityCapabilities, NetAssetRef, UniqueId and Region3int16 stop the build with an error naming the type. |

The parity gate (`lune run tests/parity.luau --corpus --strict`) builds each
project with both tools and requires the same bytes for `.rbxl`/`.rbxm`,
`.rbxlx`/`.rbxmx` and three sourcemap modes. It covers Rojo's own 47 build
tests, Umbilical's fixtures and eight open-source projects pinned by commit in
[tests/corpus.json](../../tests/corpus.json). All eight match.

| Project | What it covers | Instances |
|---|---|---:|
| [Vesteria](https://github.com/berezaa/vesteria) | a real game, meta files | 443 |
| [RbxUtil](https://github.com/Sleitnick/RbxUtil) | Wally library monorepo, `.toml`, `.json` | 117 |
| [VMF Importer](https://github.com/MaximumADHD/Roblox-Plugins) | a Studio plugin, `.rbxmx` | 306 |
| [NevermoreEngine](https://github.com/Quenty/NevermoreEngine) | large monorepo, 660 nested projects, `globIgnorePaths` | 2,447 |
| [Iris](https://github.com/SirMallard/Iris) | UI library, nested projects, `$properties` | 72 |
| [Adonis](https://github.com/Epix-Incorporated/Adonis) | 84 `.rbxm`/`.rbxmx` assets, `.model.json` | 2,638 |
| [rbx-bufferize](https://github.com/EgoMoose/rbx-bufferize) | `syncRules` | 141 |
| [Roblox gear](https://github.com/Roblox/gear) | references (`id`, `Rojo_Target_*`) | 27 |

The [Rojo bug suite](../../tests/rojobugs.luau) reproduces 23 bugs still open in
Rojo 7.7.1 against `build` and `serve`, including byte order marks in JSON, a
10,000-part model added while serving, linked folders and case-only renames on
Linux. Umbilical passes 22 cases. Rojo issue #1336 in `serve` depends on
two-way sync in [phase 9](../engineering/roadmap.md). See the
[case list](../engineering/phase6.md#rojo-bug-suite-testsrojobugsluau).

### Compared with Rojo

| | Umbilical | Rojo 7.7.1 |
|---|---|---|
| Rojo file types and project features | Byte-identical `build` and `sourcemap` on Rojo's 47 build tests and eight open-source projects | Reference implementation |
| Live sync to Studio (`serve`) | Incremental re-snapshot and tree diff (p95 75 ms on 5,000 files), every revision acknowledged | Incremental middleware watcher |
| Sourcemap for luau-lsp | `serve` keeps `sourcemap.json` current | Separate `rojo sourcemap --watch` |
| Model and plugin projects | `serve` mounts them under `ServerStorage`. Use `build --plugin --watch` for plugin work. | `build --plugin`, `--watch` |
| Studio Output in the terminal | `umbilical logs [-f]` | — |
| Luau in Edit mode from the terminal | `umbilical eval` without `LoadStringEnabled` | — |
| Studio tests from the terminal | `umbilical test --open` / `--hidden` | — |
| MCP server for AI agents | `umbilical mcp` (7 tools) | — |
| Setup check | `umbilical doctor` | — |
| Platforms | The same six as Rojo since 0.6.0, all but Windows x64 [experimental](install.md#platform-support) | Windows, macOS and Linux, on x64 and Arm |
| Two-way sync (Studio to files) | Planned for [phase 9](../engineering/roadmap.md) | `rojo syncback` from a place file |
| Build and sourcemap speed | `sourcemap` faster on all 10 benchmark projects. `build` faster on large projects, within Lune's ~51 ms startup on small ones. See [benchmarks](#benchmarks). | Reference |

`umbilical serve` listens on `127.0.0.1:34873` by default, a different port
from Rojo's default. To change it, use `--port` or `servePort` in the project
file. To write a stand-alone sourcemap in the same format as the one from
`serve`, use `umbilical sourcemap default.project.json --include-non-scripts -o sourcemap.json`.

## Benchmarks

The [build and sourcemap timings](../bench.md#build--sourcemap-ms-rojo-771-vs-umbilical)
cover 10 projects, including [Subframe](https://github.com/arthurffht/subframe).
The test compared `umbilical.exe` 0.4.0 with Rojo 7.7.1 on Windows 10
(i7-3770, 16 GB RAM), used the same output bytes, and kept the best of three
runs of `lune run tests/bench.luau --exe`. Sourcemaps included non-script
instances.

`sourcemap` ran faster than Rojo on all 10 projects. `build` ran faster on
large projects. On small builds the gap came from Lune's ~51 ms process
startup. Adonis spent much of its build in Lune's single-threaded XML reader
(76 `.rbxmx` files, 7.9 MB), while Rojo parses those files in parallel. On a
50,000-instance project, a manual comparison with 0.6.0 measured 14.3 to 15.4 s
for Umbilical and 18.3 s for Rojo.

| Live sync | Measured |
|---|---:|
| File save to live patch, 5,000-file project (includes the 30 ms debounce) | p50 57 ms, p95 75 ms |
| First sync of a 5,000-file project | 2.7 s |
| A 10,000-part model added while serving (0.6.0) | 2.7 s (10.7 s in 0.5.0) |
| Idle footprint (`umbilical serve` and native helper) | 0% CPU, 23.5 MB RAM |
| Release archive (`umbilical-0.4.0-windows-x86_64.zip`) | 5.8 MB |
