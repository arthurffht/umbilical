# Umbilical: instructions for coding agents

Umbilical is a sync, build, test and MCP bridge between files, AI agents and Roblox Studio, written in Luau for the
Lune runtime (see README.md). It is in **phase 1: technical spike**: experiments under `spike/`, results in
`docs/spike.md`. Nothing here is production code yet.

- Talk to the user in Brazilian Portuguese. Code, comments, docs and commit messages are in English.
- Luau with `--!strict`, tabs, StyLua (`stylua spike`). Lune 0.11 APIs: type definitions in
  `~/.lune/.typedefs/0.11.1/` (net, fs, process, serde, stdio, task, roblox).
- Run scripts from the repository root: `lune run spike/<path>`. Rokit provides `lune` and `rojo` (rokit.toml).
- The reference project for comparisons is Subframe at `C:\Users\arthu\Documents\Projects\subframe`: read it, never
  modify it.
- Keep each spike in its own folder under `spike/` and report measured numbers (times, sizes, memory), not guesses.
- Windows 10 and 11 only. Use `127.0.0.1`, never `localhost` (IPv6 lookups add ~2 s on Windows).
