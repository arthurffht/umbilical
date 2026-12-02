<!--
Template of the GitHub release notes. `lune run scripts/package.luau --notes <version>` fills it from the version's
section of CHANGELOG.md; the release workflow publishes the result with the title "Umbilical <version>".
Placeholders: version, summary, changes, compare, windowsZip, macosZip, plugin, sums. HTML comments are dropped.
-->
{{summary}}

## Downloads

| File | Who needs it |
|---|---|
| `{{windowsZip}}` | Windows 10/11 x64: `umbilical.exe`, `LICENSE`, `README.txt`. Rokit downloads this one. |
| `{{macosZip}}` | macOS 13+ on Apple Silicon, **experimental**: `umbilical`, `LICENSE`, `README.txt`. Rokit downloads this one on a Mac. |
| `{{plugin}}` | The Roblox Studio plugin, only for a manual install. `umbilical plugin install` already contains it. |
| `{{sums}}` | SHA-256 of the three files above. |

## Install

With [Rokit](https://github.com/rojo-rbx/rokit), in your project's `rokit.toml`:

```toml
[tools]
umbilical = "arthurffht/umbilical@{{version}}"
```

```bash
rokit install            # once per machine, Rokit first asks you to trust arthurffht/umbilical
umbilical plugin install # installs the matching Studio plugin and its toolbar icon
```

Without Rokit, unzip the file for your system, put the executable on your `PATH` and run `umbilical plugin install`. Then restart Roblox Studio.

To install only the plugin by hand, copy `{{plugin}}` into Studio's plugins folder and name it `Umbilical.rbxm`, so that a later `umbilical plugin install` replaces it instead of adding a second copy. A manual copy has no toolbar icon.

| System | Plugins folder |
|---|---|
| Windows | `%LOCALAPPDATA%\Roblox\Plugins` |
| macOS (experimental) | `~/Documents/Roblox/Plugins` |

## Platform support

| Platform | Status | How it is tested |
|---|---|---|
| Windows 10/11 x64 | Tested | CI on GitHub's Windows runners, and a real Roblox Studio on the maintainer's machine. |
| macOS 13+ on Apple Silicon | **Experimental** | Built and tested on GitHub's macOS runners without Roblox Studio. It has never run on a real Mac with Studio, because the maintainer has no Mac. |

Intel Macs and Linux are not supported. If you try Umbilical on a Mac, please [open an issue](https://github.com/arthurffht/umbilical/issues/new) with what worked and what did not. A browser download of the macOS executable is not notarized; if macOS blocks it, run `xattr -d com.apple.quarantine umbilical`.

## Verify the download

Checksums, in the folder with the downloaded files:

```bash
sha256sum -c --ignore-missing {{sums}}         # Linux tools, Git Bash on Windows
shasum -a 256 -c --ignore-missing {{sums}}     # macOS
```

Build provenance, with the [GitHub CLI](https://cli.github.com): every file, including `{{sums}}`, was built and attested by this repository's release workflow.

```bash
gh attestation verify {{windowsZip}} --repo arthurffht/umbilical --source-ref refs/tags/v{{version}}
```

## Changes

{{changes}}

**Full changelog:** {{compare}}
