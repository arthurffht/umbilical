# Install Umbilical

## Install with Rokit

Use [Rokit](https://github.com/rojo-rbx/rokit) on Windows, macOS or Linux. Every
target except Windows x64 is [experimental](#platform-support).

```bash
rokit add arthurffht/umbilical
umbilical plugin install   # the Studio plugin and its icons; restart Studio once
umbilical doctor           # checks the whole setup in under a second
```

Restart Studio after installing the plugin. Run `umbilical serve` in your project
folder and open a local place in Studio. The plugin connects automatically.

The executable bundles the Luau runtime, the Studio plugin, its icons and the
native helper. Umbilical extracts the helper once per content hash into
`%LOCALAPPDATA%\Umbilical\` on Windows, `~/Library/Caches/Umbilical/` on macOS
or `~/.cache/umbilical/` on Linux.

## Download a release

Each [release](https://github.com/arthurffht/umbilical/releases/latest) includes these files.

| File | Platform or purpose |
|---|---|
| `umbilical-<version>-windows-x86_64.zip` | Windows 10/11 x64. Contains `umbilical.exe`, `LICENSE` and `README.txt`. |
| `umbilical-<version>-windows-aarch64.zip` | Windows 11 on Arm (**experimental**, from 0.6.0) |
| `umbilical-<version>-macos-aarch64.zip` | macOS on Apple Silicon (**experimental**) |
| `umbilical-<version>-macos-x86_64.zip` | macOS on Intel (**experimental**, from 0.6.0) |
| `umbilical-<version>-linux-x86_64.zip` | Linux x64, static, any distribution (**experimental**, from 0.6.0) |
| `umbilical-<version>-linux-aarch64.zip` | Linux arm64, static, any distribution (**experimental**, from 0.6.0) |
| `umbilical-studio-plugin-<version>.rbxm` | Roblox Studio plugin for manual installation |
| `SHA256SUMS.txt` | SHA-256 of every file above |

Unzip the file for your system, put `umbilical` or `umbilical.exe` on your
`PATH` and run `umbilical plugin install`.

To install just the plugin by hand, copy the `.rbxm` into Studio's plugins folder
as `Umbilical.rbxm` and restart Studio. The folder is
`%LOCALAPPDATA%\Roblox\Plugins` on Windows, `~/Documents/Roblox/Plugins` on
macOS and Studio's own folder under WSL or Wine on [Linux](#linux). The toolbar
icon is installed by `umbilical plugin install`.

### Verify a download

From the downloads folder, check the checksum with
`sha256sum -c --ignore-missing SHA256SUMS.txt` or, on macOS,
`shasum -a 256 -c --ignore-missing SHA256SUMS.txt`.
Verify the build provenance with the [GitHub CLI](https://cli.github.com).
Replace the example filename with the archive you downloaded.

```bash
gh attestation verify umbilical-0.7.0-windows-x86_64.zip --repo arthurffht/umbilical
```

## Update

From the directory with your Rokit manifest, run `rokit update umbilical`. For
a manual install, replace the executable with the one from the new release. In
both cases, run `umbilical plugin install`, check `umbilical doctor` and restart
Studio. Studio loads `.rbxm` plugins at startup. If you copied in the standalone
plugin by hand, replace that file with the new one before restarting.

See [the changelog](../../CHANGELOG.md) for changes in each version.

## Uninstall

1. Press Ctrl+C in the server terminal or run `umbilical stop` from the project
   folder if the server is running in the background. Close Studio.
2. Remove `Umbilical.rbxm` from the Studio plugins folder used during install.
   Use the directory in `UMBILICAL_STUDIO_PLUGINS` if you set it.
3. For Rokit, remove the Umbilical entry from the `rokit.toml` where you added it.
   For a manual CLI install, delete the executable from the directory where you
   installed it.

For a full cleanup, remove the Umbilical helper cache listed above and the
`textures/Umbilical` directory from each Studio install's content folder if the
installer added icons there.

## Diagnose your setup

Run `umbilical doctor` from your project folder. For example, on Windows with
Studio connected, the report can look like this.

```text
umbilical doctor (v0.7.0)
  ok   Roblox Studio: 1 install(s) found (version-7f4fdf0456f844a4)
  ok   Studio plugin: up to date (0.7.0)
  ok   Plugin icons: Dark and Light icons installed
  ok   Hidden test flags: StudioDelayRenderThrottleOnFocusLoss configured
  ok   Native helper: windows-x86_64 (%LOCALAPPDATA%\Umbilical\umbilical-native-<hash>.exe)
  ok   Project file: Subframe (default.project.json)
  ok   Live server: running on 127.0.0.1:34873 (Subframe, r4, 1 Studio client(s))
```

On CI, `build`, `sourcemap`, `serve`, `mcp` and `doctor` run without Studio.
`doctor` reports Studio as missing and completes the diagnosis.

## Platform support

| Platform | Status | How it is tested |
|---|---|---|
| Windows 10/11 x64 | Tested | CI on GitHub's Windows runners, and a real Roblox Studio on the maintainer's machine. |
| Windows 11 on Arm | **Experimental** | Built and tested on GitHub's Windows Arm runners, without Roblox Studio. |
| macOS 13+ on Apple Silicon | **Experimental** | Built and tested on GitHub's macOS runners, without Roblox Studio. It has never run on a real Mac with Studio. |
| macOS 13+ on Intel | **Experimental** | Built and tested on GitHub's Intel macOS runners, without Roblox Studio. |
| Linux x64 and arm64 | **Experimental** | Built and tested on GitHub's Ubuntu runners (x64 and Arm). Studio itself never tried. See [Linux](#linux). |

Every target also ran an hour of random file churn against `serve` with no crash
([soak test](../engineering/phase6.md#soak-testssoakluau-githubworkflowssoakyml)). The maintainer
has only a Windows x64 machine, so CI alone covers the other platforms. If you
try Umbilical on one of them, [open an issue](https://github.com/arthurffht/umbilical/issues/new)
with what worked and what did not.

The macOS executable is unnotarized. If macOS blocks a browser download, verify
the download and run `xattr -d com.apple.quarantine umbilical`.

### Linux

Roblox Studio does not run natively on Linux. Run the Umbilical CLI (`build`,
`sourcemap`, `serve`, `mcp`, `doctor` and the `--watch` commands) on Linux
and connect to Studio with one of these setups.

- **WSL.** Run Umbilical inside WSL and Studio on Windows. Studio should reach
  `serve` at `127.0.0.1` through WSL's loopback forwarding. This setup still
  needs testing. If the plugin cannot connect, turn on WSL's mirrored networking
  mode. `umbilical plugin install` finds the Windows user's plugins folder.
  Keep the project in WSL's own file system (`~/...`). On a Windows drive
  (`/mnt/c/...`), inotify misses changes, so Umbilical uses slower polling.
  `umbilical doctor` shows which mode it uses.
- **Wine, including Vinegar.** `umbilical plugin install` finds the plugins
  folder in Vinegar's prefix (`~/.local/share/vinegar` or the Flatpak's
  directory under `~/.var/app/org.vinegarhq.Vinegar`), `$WINEPREFIX` or
  `~/.wine`. Wine shares the host's network, so the plugin reaches `serve`
  on `127.0.0.1`.
- **Dev containers and Codespaces.** Run `serve` in the container and forward
  its port to `127.0.0.1` on your machine. If you use VS Code, forward it from
  the Ports view. The plugin then connects as usual.

Set `UMBILICAL_STUDIO_PLUGINS=<folder>` to choose the plugins folder and
`UMBILICAL_WATCH=poll` to force polling. Umbilical polls automatically on network
drives, WSL's `/mnt` and FUSE mounts.

`umbilical test --hidden` requires Studio on Windows or macOS. On Linux, use
`umbilical test --open` with the Studio you have connected. Linux has no status
icon yet.
