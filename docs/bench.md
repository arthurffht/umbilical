# Umbilical Benchmarks

Mode: build/umbilical.exe | Best of 3 runs

Notes:
- `build/umbilical.exe` process startup overhead: ~51.1 ms (best of 5 runs of `build/umbilical.exe version`), which accounts for the 5–18 ms difference vs Rojo on tiny/small builds (`subframe`, `vesteria`, `rbx-util`, `iris`, `roblox-gear`).
- `adonis` build (992 ms vs Rojo 773 ms) is limited by Lune's single-threaded `roblox.deserializeModel` (~650–785 ms across 76 `.rbxmx` files, 7.87 MB XML) + `roblox.serializePlace` (~80 ms), whereas Rojo parses `.rbxmx` files in parallel across CPU cores via `rayon`.

## Build & Sourcemap (ms, Rojo 7.7.1 vs Umbilical)

| Project | Rojo Build | Umbilical Build | Ratio | Rojo Sourcemap | Umbilical Sourcemap | Ratio |
|---|---:|---:|---:|---:|---:|---:|
| subframe | 104 | 109 | 1.06x | 106 | 70 | 0.66x |
| vesteria | 237 | 245 | 1.03x | 234 | 107 | 0.46x |
| rbx-util | 123 | 141 | 1.14x | 126 | 76 | 0.60x |
| vmf-importer-plugin | 103 | 96 | 0.93x | 89 | 60 | 0.67x |
| nevermore | 1334 | 1045 | 0.78x | 1420 | 724 | 0.51x |
| iris | 95 | 108 | 1.14x | 95 | 59 | 0.62x |
| adonis | 773 | 992 | 1.28x | 750 | 283 | 0.38x |
| rbx-bufferize | 115 | 96 | 0.83x | 122 | 67 | 0.55x |
| roblox-gear | 81 | 91 | 1.12x | 83 | 60 | 0.72x |
| synth-5000 | 1591 | 1363 | 0.86x | 1886 | 698 | 0.37x |

## Serve (5000-file synthetic project)

| Metric | Value |
|---|---:|
| First sync (spawn to WebSocket `sync`) | 2708 ms |
| Server initial snapshot ready | 2352 ms |
| Patch latency min (50 edits) | 33 ms |
| Patch latency p50 (50 edits) | 48 ms |
| Patch latency p95 (50 edits) | 66 ms |
| Patch latency max (50 edits) | 69 ms |

## Baseline (before Phase 6 optimizations)

### Build & Sourcemap (ms, Rojo 7.7.1 vs Umbilical)

| Project | Rojo Build | Umbilical Build | Ratio | Rojo Sourcemap | Umbilical Sourcemap | Ratio |
|---|---:|---:|---:|---:|---:|---:|
| subframe | 118 | 127 | 1.08x | 118 | 111 | 0.94x |
| vesteria | 235 | 465 | 1.98x | 242 | 459 | 1.90x |
| rbx-util | 129 | 204 | 1.58x | 130 | 194 | 1.49x |
| vmf-importer-plugin | 92 | 113 | 1.23x | 93 | 91 | 0.98x |
| nevermore | 1598 | 2760 | 1.73x | 1473 | 2643 | 1.79x |
| iris | 110 | 135 | 1.23x | 109 | 116 | 1.06x |
| adonis | 797 | 1623 | 2.04x | 770 | 1468 | 1.91x |
| rbx-bufferize | 147 | 174 | 1.18x | 134 | 154 | 1.15x |
| roblox-gear | 88 | 156 | 1.77x | 91 | 131 | 1.44x |
| synth-5000 | 1821 | 3854 | 2.12x | 1833 | 3925 | 2.14x |

### Serve (5000-file synthetic project, 10 edits baseline)

| Metric | Value |
|---|---:|
| First sync (spawn to WebSocket `sync`) | 5280 ms |
| Server initial snapshot ready | 4475 ms |
| Patch latency min (10 edits) | 4068 ms |
| Patch latency p50 (10 edits) | 4307 ms |
| Patch latency p95 (10 edits) | 8417 ms |
| Patch latency max (10 edits) | 8417 ms |

## Profile breakdown (before optimizations, `lune run`)

### NevermoreEngine (2,447 instances, 2,649,069 build bytes, 260,685 sourcemap bytes)

Unwrapped phase breakdown:
- **Build total: 1845.9 ms**
  - `snapshot.fromProject`: **1715.4 ms (92.9%)**
  - `dom.instantiate`: **53.0 ms (2.9%)**
  - `roblox.serializeModel`: **77.5 ms (4.2%)**
- **Sourcemap total: 1726.6 ms**
  - `snapshot.fromProject`: **1619.8 ms (93.8%)**
  - `sourcemap.encode`: **106.8 ms (6.2%)**

Instrumented sub-phases (measured across 1 build + 1 sourcemap; divide call counts by 2 for per-run):
- `common.readSource` (3,124 calls / 1,562 per run): **781.1 ms** (~390 ms/run; sub-breakdown on 1,556 scripts: `fs.readFile` 175.8 ms, `utf8.len` 30.3 ms, unconditional `string.gsub("\r\n", "\n")` 188.6 ms vs `find`+`gsub` 1.2 ms)
- `vfs.isFile` (48,786 calls / 24,393 per run): **722.6 ms self, 1012.7 ms incl.**
- `vfs.isDir` (6,424 calls / 3,212 per run): **560.1 ms self, 621.0 ms incl.** (OS `fs.isDir` per existing entry + path splitting)
- `glob.matches` (87,524 calls / 43,762 per run): **404.7 ms** (19 default sync rules + `globIgnorePaths` per entry)
- `path.*` (`normalize` 54,474 calls: 379.8 ms; `fileName` 42,769 calls: 347.9 ms; `join` 51,330 calls: 136.6 ms self / 529.4 ms incl.; `parent` 39,979 calls: 75.0 ms; `stripPrefix` 64,224 calls: 64.7 ms; `isAbsolute` 51,330 calls: 43.9 ms; `relative` 1,848 calls: 15.1 ms; `display` 3,144 calls: 9.2 ms self / 44.2 ms incl.)
- `project.load` + `jsonc.readFile` + `jsonc.decode` (1,048 calls / 524 nested projects per run): **370.2 ms incl.** (character-by-character `jsonc.strip` loop on every `.project.json` and `.meta.json`)

### Adonis (2,638 instances, 1,767,319 build bytes, 88,465 sourcemap bytes)

Unwrapped phase breakdown:
- **Build total: 1366.3 ms**
  - `snapshot.fromProject`: **1121.6 ms (82.1%)**
  - `dom.instantiate`: **166.7 ms (12.2%)**
  - `roblox.serializePlace`: **78.1 ms (5.7%)**
- **Sourcemap total: 1072.4 ms**
  - `snapshot.fromProject`: **1050.1 ms (97.9%)**
  - `sourcemap.encode`: **22.3 ms (2.1%)**

Instrumented sub-phases (across 1 build + 1 sourcemap):
- `middleware.rbxmx` (152 calls / 76 `.rbxmx` files per run, 7.87 MB total): **2584.3 ms** (~1,292 ms wrapped, **785.3 ms** pure `roblox.deserializeModel` + 19.9 ms `fs.readFile` + 7.2 ms `GetChildren`)
- `common.readSource` (922 calls / 461 per run): **342.6 ms**
- `dom.instantiate` (1 call): **166.7 ms** unwrapped (336.4 ms wrapped; $O(N^2)$ per-node `Clone()` + `Destroy()` across 1,753 `.rbxmx` descendants, `pcall` closure allocations in `apply` and `refPropertiesOf`, and repeated `effectiveAttributes` calls in `refLookup` + `targetRefs`)
- `vfs.isDir` (1,410 calls): **253.2 ms self**, `vfs.isFile` (7,711 calls): **134.2 ms self**, `glob.matches` (11,338 calls): **168.1 ms**, `path.*`: ~250 ms.
