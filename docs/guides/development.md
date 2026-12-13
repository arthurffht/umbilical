# Build Umbilical from source

Umbilical takes its name from the cable plugged into a race car in the garage
to load firmware, read telemetry and run checks. It is written in Luau on
[Lune](https://lune-org.github.io/docs) and ships as one executable that links
your local project to Roblox Studio.

Install [Rokit](https://github.com/rojo-rbx/rokit) on a
[supported platform](../start/install.md#platform-support). Run
`rokit install` from the repository root, followed by the checks you need.

```bash
lune run scripts/check.luau
lune run scripts/check.luau --exe
lune run scripts/check.luau --exe --studio
lune run scripts/check.luau --corpus
```

- The base command checks icons, builds the plugin and native helper, then
  checks formatting and types (CLI and plugin). It runs unit, native helper,
  Rojo parity, serve, Rojo bug, watch and MCP suites.
- `--exe` also builds the standalone executable (`build/umbilical.exe` on
  Windows) and reruns the native helper, parity, serve, Rojo bug, watch and
  MCP suites against that build.
- `--studio` adds the end-to-end test in a real hidden Roblox Studio.
- `--corpus` adds eight open-source projects to the Rojo parity check.
  It takes about three minutes the first time.

## Regenerate screenshots and diagrams

On Windows, `lune run scripts/screenshots.luau` captures the panel in a
separate Studio it starts off screen. `lune run scripts/readme-art.luau`
draws the diagram and renders the hero and panel gallery with headless
Chrome or Edge. The generated images live in `assets/readme/`.
