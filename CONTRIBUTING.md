# Contributing to Umbilical

Umbilical is a build, sync, test and MCP bridge that replaces Rojo for local Roblox development. It is written in
Luau for [Lune](https://lune-org.github.io/docs). Contributions of every size are welcome, including a one-line fix to
this file.

## Ways to help

- **Bug reports.** Use the [bug report form](.github/ISSUE_TEMPLATE/bug_report.yml). It asks for the output of
  `umbilical version`, the component, and steps to reproduce. A small project or a failing file attached to the issue
  saves a round of questions.
- **Documentation.** [README.md](README.md), the files in [docs/](docs/README.md) and the CLI help are part of the product.
  If a command confused you, the page that should have explained it needs fixing.
- **Fixtures and tests.** [tests/fixtures/](tests/fixtures) holds Rojo projects the parity gate builds. A minimal
  project that shows a Rojo behaviour we get wrong is one of the most useful contributions there is.
- **Studio plugin interface.** [plugin/UI.luau](plugin/UI.luau) is the panel in Studio. It follows Roblox's UI
  styling; screenshots of a broken layout in dark or light theme are useful, and so are small fixes.
- **Platform testing.** Windows 10/11 x64 is the supported platform. macOS (Apple Silicon and Intel), Linux (x64 and
  arm64) and Windows on Arm are experimental: they are built and tested on GitHub's runners, but have not run on real
  hardware with Studio. If you own that hardware, a report is worth more than a CI pass. Include the OS and Studio
  version, the output of `umbilical doctor`, what worked, and what did not.

## Setup

1. Install [Rokit](https://github.com/rojo-rbx/rokit).
2. Run `rokit install` from the repository root. It provides the pinned tools from [rokit.toml](rokit.toml):
   `lune`, `stylua`, `darklua`, `luau-lsp` and `rojo` (the parity gate compares against upstream Rojo 7.7.1).
3. Run everything from the repository root, as `lune run <script>`.

The native helper is compiled by `scripts/native.luau`. On Windows and Linux it downloads a pinned Zig toolchain (about
400 MB) into a shared cache once and reuses it across checkouts; on macOS it uses the Xcode command line tools. The
first check is slower while that happens.

## Layout

- [src/](src): the command line, build, serve, test and MCP code.
- [src/lib/](src/lib): shared code, including the instance tree that build, sourcemap and serve use.
- [plugin/](plugin): the Roblox Studio plugin, in Roblox Luau.
- [native/](native): the native helper (Zig on Windows and Linux, Swift on macOS).
- [tests/](tests): unit tests, Rojo parity, fixtures, end-to-end and Studio tests.
- [scripts/](scripts): checks, packaging, icons and screenshot tooling.
- [docs/](docs/README.md): guides, reference, evidence and engineering history.
- [examples/](examples): small sample projects; [first-fix](examples/first-fix/README.md) is the one the README uses.

## Before a pull request

Run:

```bash
lune run scripts/check.luau
```

It must end with `CHECK OK`. The check runs, in order: icon freshness, plugin build, native helper build, StyLua format
check, `luau-lsp analyze` for the tool and for the plugin (against pinned Roblox type definitions), unit tests, native
helper tests, byte parity with Rojo 7.7.1, serve end to end, the Rojo bug suite, the watch commands and the MCP end to
end test.

Optional flags:

- `--fix` formats the code instead of only checking the format.
- `--exe` builds `build/umbilical.exe` and repeats the integration tests against that executable.
- `--studio` also runs the plugin in a hidden Roblox Studio (about 25 s). It needs Studio installed.
- `--corpus` adds 8 open-source projects to the parity run; the first run takes about 3 minutes, then the downloads
  are cached.

An offline contribution needs no paid AI service, no Roblox Studio and no cloud credentials. A documentation change or
a unit test is fully checked by `lune run scripts/check.luau` alone.

## Code style

- Luau with `--!strict`. Indent with tabs; [stylua.toml](stylua.toml) is the formatter's configuration.
- Use `127.0.0.1`, never `localhost`.
- Tests never hard-code a port; pick a free one, as `tests/serve.luau` does.
- Keep behaviour identical to Rojo 7.7.1 where the parity gate covers it. If a difference is intentional, say so in
  the pull request and add a test that shows it.
- Write code, comments, documentation and commit messages in plain English.
- When you add a source or test file, add it to the file lists in `scripts/check.luau` so formatting, types and tests
  cover it.

## Commits and pull requests

- Keep pull requests small and focused: one behaviour change per pull request, with a test that fails before the change
  and passes after it. A fix and a refactor belong in separate pull requests.
- Commit messages start with a type, such as `docs:`, `feat:`, `fix:` or `test:`, followed by a short summary.
- Describe what you measured (numbers are better than adjectives) and what you did not verify in the pull request.
  CI runs the check on Windows x64 and Arm, macOS and Linux; the Studio test only runs locally with `--studio`.
- Update the verification checkboxes in the pull request template.

## Attribution

- Commits are authored by you, using your own Git identity. Configure `git config user.name` and
  `git config user.email` in your checkout, and do not commit with someone else's identity.
- AI tools are not listed as authors or co-authors. Do not add their names to the author or co-author fields and do
  not add generated-by trailers.
- If AI assistance was material, say so in the pull request description and describe how a human verified the change:
  what was read, run and measured.
- Every human co-author keeps credit. Add them with a `Co-authored-by: Name <email>` trailer in the commit message.

## Review and releases

The maintainer reviews pull requests and may ask for a measurement or a smaller diff. Releases follow
[CHANGELOG.md](CHANGELOG.md), which uses [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and
[Semantic Versioning](https://semver.org/). Before 1.0, a minor version may change behaviour.

## Code of conduct

Be respectful and assume good faith. Report problems privately to the maintainer through GitHub
([arthurffht](https://github.com/arthurffht)), not in a public issue.
