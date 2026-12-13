# Engineering history

This status log covers phases 1 to 6. See the [changelog](../../CHANGELOG.md) for later releases.

- Phase 1 (technical spike) is done: results, decided architecture and the phase 2 plan are in the [spike report](spike.md).
  The [spike code](../../spike) is preserved for reference.
- Phase 2 (done, 2026-12-01): parity, so Subframe drops Rojo. Steps, in order (each one tested before the next):
  1. Done (2026-12-01, [phase2.md](phase2.md)): `umbilical build` + `umbilical sourcemap`, same bytes as Rojo 7.7.1
     for Subframe and `tests/fixtures/full`. Gate: `lune run tests/parity.luau` (keep it green in every step).
  2. Done (2026-12-01, [phase2.md](phase2.md), [protocol reference](../reference/protocol.md)): `umbilical serve`. Test:
     `lune run tests/serve.luau` (Lune client mirroring the tree).
  3. Done (2026-12-01, [phase2.md](phase2.md)): Studio plugin v0 in `plugin/`, `umbilical plugin install`. Test in a real
     hidden Studio: `lune run tests/studio.luau` (or `scripts/check.luau --studio`).
  4. Done (2026-12-01, [phase2.md](phase2.md)): CI and release workflows; v0.1.0 published (the repository is now
     public) and installed with Rokit (`arthurffht/umbilical@0.1.0`).
  5. Done (2026-12-01, [phase2.md](phase2.md)): Subframe uses `arthurffht/umbilical@0.1.1` (PR #8 merged); the Rojo fork,
     its local clone and its Studio plugin are deleted. **Phase 2 is done.**
- **Phase 3 (done, 2026-12-01, [phase3.md](phase3.md)):** tests in the Studio you have open (`umbilical test --open` /
  `--hidden`), `umbilical mcp` tools (status, tree, logs, eval, playtest, test), live `LogService.MessageOut`
  streaming, redesigned theme-aware plugin UI (`plugin/UI.luau`) and custom icon (`assets/icon.png`).
- **Phase 4 (done, 2026-12-02, [phase4.md](phase4.md)):** every Rojo file type and project feature (middlewares in
  `src/lib/middleware/`), references, `build --watch/--plugin`, `sourcemap --watch`, serve writes `sourcemap.json`
  and serves model projects. Gates: Rojo's 47 build tests and the 8-project corpus (`tests/corpus.json`), same bytes:
  `lune run tests/parity.luau --corpus --strict`.
- **Phase 5 (done, 2026-12-02, [phase5.md](phase5.md), released as v0.4.0):** macOS on Apple Silicon (experimental: built
  and tested on CI without Studio, never run on a real Mac), native helpers (Zig, Swift), incremental `serve` (phase
  6's speed work), 25 review fixes ([phase5-review.md](phase5-review.md)), icons, status icon, release layout.
- v0.5.0 (2026-12-08): the plugin syncs published (cloud) places after Enable Sync is clicked.
- **Phases 6 to 11 (next, [roadmap.md](roadmap.md), proposed 2026-12-08):** every platform Rojo ships (Linux, ARM) and the
  Rojo bug suite (6), Roblox cloud: publish, cloud tests, assets (7), one tool instead of the toolchain (8), safe
  two-way sync (9), agents and editors (10), 1.0 (11). Each phase has a measured gate; the scoreboard there defines
  "better than Rojo", now also against Roblox's own Script Sync and Studio MCP.
- **Phase 6 (in progress on branch `phase6`, [phase6.md](phase6.md)):** Linux x64/arm64, Windows on Arm and Intel Macs
  (experimental: tested only on GitHub's runners, no hardware), the Rojo bug suite (`tests/rojobugs.luau`), the
  Studio panel redesigned on Roblox's UI styling (StyleSheet, StyleQuery) and a new README with generated pictures
  (`scripts/screenshots.luau`, `scripts/readme-art.luau`).
