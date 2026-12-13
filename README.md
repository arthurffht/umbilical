<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/readme/hero-dark.png" />
  <source media="(prefers-color-scheme: light)" srcset="assets/readme/hero-light.png" />
  <img alt="Umbilical serves the FirstFix sample. A test fails, saving the fix to Score.luau syncs the edit to Roblox Studio, and rerunning the test passes." src="assets/readme/hero-dark.png" width="100%" />
</picture>

**Sync files, find Roblox errors and rerun playtests from your editor.**

[![Release](https://img.shields.io/github/v/release/arthurffht/umbilical?style=flat-square&logo=github&label=release&color=f97316)](https://github.com/arthurffht/umbilical/releases/latest)
[![CI](https://img.shields.io/github/actions/workflow/status/arthurffht/umbilical/ci.yml?branch=main&style=flat-square&logo=githubactions&label=CI)](https://github.com/arthurffht/umbilical/actions/workflows/ci.yml)
[![Downloads](https://img.shields.io/github/downloads/arthurffht/umbilical/total?style=flat-square&color=10b981)](https://github.com/arthurffht/umbilical/releases)
[![License: MPL-2.0](https://img.shields.io/badge/license-MPL--2.0-3b82f6?style=flat-square)](LICENSE)

[Documentation](docs/README.md) · [Início rápido em português](docs/start/quickstart.pt-BR.md)

</div>

## Try the sample

Install the CLI with [Rokit](https://github.com/rojo-rbx/rokit).

```bash
rokit add arthurffht/umbilical
```

You can also download the zip for your system from [Releases](https://github.com/arthurffht/umbilical/releases/latest),
extract it and put the executable on your `PATH`.

```bash
umbilical plugin install
```

Restart Roblox Studio and open a new local place. Get the sample, find the source
file for its `Score` module and start syncing.

```bash
git clone https://github.com/arthurffht/umbilical
cd umbilical/examples/first-fix
umbilical locate . --instance ReplicatedStorage.Shared.Score
umbilical serve
```

When the Umbilical panel shows **In sync**, run the sample's spec from a second
terminal in `examples/first-fix`.

```bash
umbilical test --open
```

Follow the [sample walkthrough](examples/first-fix/README.md) to fix the failing spec
and rerun it. Press Ctrl+C in the server terminal to stop syncing.
See [uninstall instructions](docs/start/install.md#uninstall) to remove the plugin and CLI.

## Bring a Rojo project

Keep your existing `default.project.json` and make a clean Git checkpoint.
Run a local build to check the project before connecting Studio.
Stop Rojo's sync session before starting `umbilical serve`.
See [Migrate from Rojo](docs/start/migrate-from-rojo.md) for the dry run, differences and rollback.

## Connect an agent

Point your MCP client at `umbilical mcp`.

```json
{
  "mcpServers": {
    "umbilical": {
      "command": "umbilical",
      "args": ["mcp"]
    }
  }
}
```

`umbilical_status`, `umbilical_locate`, `umbilical_tree`, `umbilical_logs`, `umbilical_eval`, `umbilical_playtest`, `umbilical_test`

See the [agent guide](docs/guides/agents.md) and the [MCP reference](docs/reference/mcp.md).

## Measured, not claimed

- **Same bytes as Rojo 7.7.1** on Rojo's 47 build tests and on 8 open-source projects, NevermoreEngine and Adonis
  among them.
- **23 open Rojo bugs** reproduced in a test suite: 22 pass, 1 expected failure documented.
- **Sourcemap faster than Rojo** on all 10 benchmarked projects; a saved file reaches Studio in 66 ms (p95).
- **One hour of random file churn** on six platforms with zero failures.

Every number comes with the command that reproduces it: see the [evidence](docs/evidence/README.md).

## Platform support

- Windows 10/11 x64 is tested in CI and with Roblox Studio.
- Windows 11 on Arm is **Experimental**.
- macOS 13+ on Apple Silicon is **Experimental**.
- macOS 13+ on Intel is **Experimental**.
- Linux x64 and arm64 are **Experimental**.

See [platform testing and setup](docs/start/install.md#platform-support) and
[Compared with Rojo](docs/start/migrate-from-rojo.md#compared-with-rojo).

## Community

[Open an issue](https://github.com/arthurffht/umbilical/issues/new),
[contribute](CONTRIBUTING.md) or [report a security issue](SECURITY.md).
Everyone here follows the [code of conduct](CODE_OF_CONDUCT.md).

## License

Mozilla Public License 2.0 ([LICENSE](LICENSE)).

Maintained by [Arthur S. Santos](https://github.com/arthurffht).
