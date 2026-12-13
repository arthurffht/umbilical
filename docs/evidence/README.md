# Evidence: what is measured, and how to check it yourself

Umbilical claims to replace Rojo and to let an agent drive Roblox Studio. This page lists what backs those claims:
the gate, the number, the date it was measured and the command that reproduces it. The last section lists what is
**not** verified yet.

Everything below runs from a clone of this repository with [Rokit](https://github.com/rojo-rbx/rokit) installed
(`rokit install`). The full local gate is one command:

```sh
lune run scripts/check.luau          # format, types, unit tests, Rojo parity, serve, watch, MCP, Rojo bug suite
lune run scripts/check.luau --studio # also runs the Studio plugin in a hidden Roblox Studio (Windows, macOS)
```

## Same bytes as Rojo 7.7.1

`umbilical build` and `umbilical sourcemap` produce the same bytes as Rojo 7.7.1. The parity gate builds every
project with both tools and compares the files byte for byte (binary `.rbxl`/`.rbxm`), the XML trees
(`.rbxlx`/`.rbxmx`) and the sourcemaps.

| Gate | Result | Reproduce |
|---|---|---|
| Rojo's own build tests (`rojo-test/build-tests`, 47 projects) | 47 of 47, nothing pending | `lune run tests/parity.luau --strict` |
| 8 open-source projects pinned by commit ([`tests/corpus.json`](../../tests/corpus.json)) | 8 of 8 | `lune run tests/parity.luau --corpus --strict` |
| [Subframe](https://github.com/arthurffht/subframe), the project Umbilical was built for | same bytes; Subframe has used Umbilical instead of Rojo since 0.1.1 | `lune run tests/parity.luau` |

The corpus: [Vesteria](https://github.com/berezaa/vesteria), [RbxUtil](https://github.com/Sleitnick/RbxUtil),
[MaximumADHD's plugins](https://github.com/MaximumADHD/Roblox-Plugins),
[NevermoreEngine](https://github.com/Quenty/NevermoreEngine) (2,447 instances, 2.6 MB),
[Iris](https://github.com/SirMallard/Iris), [Adonis](https://github.com/Epix-Incorporated/Adonis) (84 model files),
[rbx-bufferize](https://github.com/EgoMoose/rbx-bufferize) and [Roblox's gear](https://github.com/Roblox/gear)
(references). The first `--corpus` run fetches them into `build/corpus/` (about 3 minutes).

## Open Rojo bugs, reproduced

[`tests/rojobugs.luau`](../../tests/rojobugs.luau) reproduces 23 bugs that were open in Rojo 7.7.1 on 2026-12-08
(BOMs, `Color3uint8`, Unicode names, case-only renames, linked folders, a 10,000-part model while serving, random
file churn and more). 22 pass; 1 is an expected failure that is documented (#1336 while serving: Lune cannot decode
TweenInfo attributes). The case-by-case table is in [phase 6](../engineering/phase6.md#rojo-bug-suite-testsrojobugsluau).

Reproduce: `lune run tests/rojobugs.luau` (about 60 s; also part of `check`).

## Speed

Best of 3 runs of the compiled executable against Rojo 7.7.1 on Windows x64
([full table and profile](../engineering/bench.md)). A ratio under 1 means Umbilical is faster.

| Project | Build: Rojo / Umbilical | Sourcemap: Rojo / Umbilical |
|---|---:|---:|
| NevermoreEngine | 1334 / 1045 ms (0.78x) | 1420 / 724 ms (0.51x) |
| Adonis | 773 / 992 ms (1.28x) | 750 / 283 ms (0.38x) |
| Subframe | 104 / 109 ms (1.06x) | 106 / 70 ms (0.66x) |
| synthetic, 5,000 files | 1591 / 1363 ms (0.86x) | 1886 / 698 ms (0.37x) |

The sourcemap is faster on all 10 projects. Builds of small projects are 5 to 18 ms slower, which is
Lune's start-up time (about 51 ms). Adonis is slower to build because Lune parses its 7.87 MB of XML models on one
thread.

`serve` on the 5,000-file project: first sync in 2.7 s. The time from a file save to the patch reaching the
client over 50 edits was p50 48 ms, p95 66 ms and max 69 ms, including the watcher's 30 ms quiet window.

Reproduce: `lune run tests/bench.luau --exe`.

## Long runs without a crash

[`tests/soak.luau`](../../tests/soak.luau) writes random changes (scripts, folders, meta and model files, moves, a
nested project that vanishes) against `serve` for an hour. After each 30 s round the served tree must equal a fresh
snapshot. Run on 2026-12-08 on GitHub's six runners:

| Runner | Changes | Rounds | Slowest catch-up | Failures |
|---|---:|---:|---:|---:|
| Windows x64 | 171,487 | 112 | 0.14 s | 0 |
| Windows on Arm | 164,995 | 112 | 0.21 s | 0 |
| macOS, Apple Silicon | 208,622 | 112 | 0.14 s | 0 |
| macOS, Intel | 236,181 | 112 | 0.29 s | 0 |
| Linux x64 | 262,079 | 113 | 0.08 s | 0 |
| Linux arm64 | 262,088 | 113 | 0.09 s | 0 |

Reproduce: push a `soak/**` branch to a fork (the `soak` workflow), or run `lune run tests/soak.luau` locally.

## The plugin and tests in a real Roblox Studio

[`tests/studio.luau`](../../tests/studio.luau) launches a hidden Roblox Studio and installs the plugin. It then
checks the sync, the patches, the log stream and the panel's buttons. Each test pins its own port, so it never
touches a Studio you have open. Studio's CLI only runs on Windows and macOS, so this runs on the maintainer's machine
and not on CI.

What a run of the published-place flow (0.7.0, 2026-12-13) measured:

1. **First connection.** The panel asks, nothing is applied and no client is started. Clicking **Always for this
   place** syncs the place.
2. **The same place, reopened.** It synced with **no click** in 13.5 s, counted from Studio's launch.
3. **Another checkout on the same port.** The panel asks again. It does not apply another project's files to a
   remembered place. **Forget place** removes the record, and the next connection asks again.

The design behind it is in [pairing](../engineering/pairing.md).

Reproduce: `lune run tests/studio.luau` (Windows or macOS, with Roblox Studio installed).

## An agent fixing a real bug

[`examples/first-fix`](../../examples/first-fix) is a small game with one planted bug and a spec that runs inside
Studio. `umbilical test --hidden` on it, measured on 2026-12-13:

| State | Result | Time |
|---|---|---:|
| With the bug | `TEST FAILED`, the 5 failing checks listed | 29.7 s |
| After the one-line fix | `TEST OK` | 15.8 s |

An agent goes through the same loop over MCP: `locate` the code, read it, fix it, call `test`. The
[agent guide](../guides/agents.md) has the setup for Codex, Claude Code and other MCP clients.

## Every commit, every platform

The [`ci` workflow](../../.github/workflows/ci.yml) runs `check --exe` on six GitHub runners: Windows x64,
Windows on Arm, macOS on Apple Silicon and Intel, Linux x64 and arm64. It covers parity, serve, watch, MCP and
the Rojo bug suite against the compiled executable. Before 0.7.0 was released, all six passed on the merged
commit ([run 49171799311](https://github.com/arthurffht/umbilical/actions/runs/49171799311)).

Each release builds the six executables with provenance attestations and `SHA256SUMS.txt`. A last job installs the
published version with Rokit on all six runners and builds a fixture with it. To check a download, see
[install](../start/install.md).

## Not verified yet

- **Real hardware.** Linux, Windows on Arm and Intel Macs run only on GitHub's runners. Apple Silicon Macs have
  never been run outside CI either: the maintainer has no Mac. Roblox Studio has no Linux version, so on Linux
  the tool can build, serve and run MCP, but not tests in Studio.
- **Team Create.** Two-way sync and Team Create sessions are not handled. The plugin's remembered places are
  per device, and this has not been tried with several editors in one place.
- **Very large places.** The plugin hashes the synced services to decide whether a place changed. The time this
  takes has not been measured on a place much larger than the corpus.
- **Other people's projects.** Beyond the 8-project corpus and Subframe, no other project's results are known.
  Please [report](https://github.com/arthurffht/umbilical/issues/new/choose) what works and what does not.
