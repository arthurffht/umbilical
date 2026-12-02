# Umbilical

In motorsport, the umbilical is the cable that links a car in the garage to the team's computers: new software
goes in, telemetry comes out, and checks run before the car goes on track. Umbilical does that between your files,
your AI agents and Roblox Studio.

Status: **phase 3 done** (v0.2.0, [docs/phase3.md](docs/phase3.md); phase 2 parity in [docs/phase2.md](docs/phase2.md)).
`umbilical build` and `umbilical sourcemap` match Rojo 7.7.1 byte for byte for Subframe; `umbilical serve` syncs into
Studio and streams logs/RPCs through the Umbilical plugin (`umbilical plugin install`; [docs/protocol.md](docs/protocol.md));
`umbilical test` runs Edit-mode scripts and Play Solo tests in either the open Studio or a hidden Studio; and
`umbilical mcp` exposes all of it to AI agents over stdio. Phase 1 results: [docs/spike.md](docs/spike.md).

## Goal
One small tool, written in Luau and shipped as a single Windows executable, that replaces Rojo for projects like
[Subframe](https://github.com/arthurffht/subframe):

| Command | Does |
|---|---|
| `umbilical build` | Builds `.rbxl` / `.rbxm` from a Rojo-compatible `default.project.json` |
| `umbilical serve` | Live sync into Studio over a WebSocket; survives branch switches and deleted folders by design |
| `umbilical test` | Autonomous Studio tests: hidden Studio through its official CLI, or the Studio you have open |
| `umbilical mcp` | MCP server for AI agents: sync status, Studio tree, tests, filtered logs, Luau in Edit mode |
| `umbilical sourcemap` | Sourcemap for luau-lsp |

Plus a Studio plugin with a compact UI, no confirmation prompts, local places only, and every state it shows also
available as JSON for agents.

## License
Mozilla Public License 2.0 ([LICENSE](LICENSE)).
