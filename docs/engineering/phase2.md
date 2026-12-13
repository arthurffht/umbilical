# Phase 2: parity, so Subframe drops Rojo

Plan and order in [the engineering history](history.md); phase 1 results in [spike.md](spike.md).

## Step 1: `umbilical build` and `umbilical sourcemap` (2026-12-01, done)

**Gate passed: the same bytes as Rojo 7.7.1** for Subframe's place and model and for all three sourcemap modes,
from source (`lune run src/main.luau`) and from the compiled `umbilical.exe`.

```
lune run scripts/check.luau --exe     # format, types, unit tests, parity (source and exe)
lune run tests/parity.luau            # the parity gate alone
```

### What it does
Command line compatible with Rojo's, so Subframe's scripts only change the program name:

```
umbilical build [PROJECT] -o <FILE>    # .rbxl, .rbxlx, .rbxm, .rbxmx
umbilical sourcemap [PROJECT] [-o <FILE>] [--include-non-scripts] [--absolute]
```

The rules are Rojo's (read from its source, https://github.com/rojo-rbx/rojo/tree/v7.7.1: `src/snapshot_middleware`,
`src/resolution.rs`):
- Project files: `name`, `tree`, `$className`, `$path` (string or `{ "optional": ... }`), `$properties`,
  `$attributes`, `$ignoreUnknownInstances`, `globIgnorePaths` (globset semantics, `!` negation),
  `emitLegacyScripts`, nested `*.project.json` and folders with `default.project.json`, JSONC (comments, trailing
  commas), unknown fields refused. Class inference for services, `StarterPlayerScripts`, `StarterCharacterScripts`,
  `Terrain`.
- Files: `.luau`/`.lua` scripts (`.server`, `.client`, `.plugin`, modules), `init.*` scripts in folders, `.txt`
  (StringValue), `*.meta.json(c)` and `init.meta.json(c)` (properties, attributes, `className` for folders,
  `ignoreUnknownInstances`). Script sources are read as UTF-8 with CRLF turned into LF, like Rojo.
- Values: Rojo's ambiguous forms (`[x, y, z]`, `"Asphalt"`, 12-number CFrame, ...) resolved from the reflection
  database, and the explicit forms `{ "<Type>": ... }` for Bool, String, numbers, Vector2/3 (and int16),
  Color3, Color3uint8, CFrame (`position` + `orientation`), UDim, UDim2, Enum, BrickColor, NumberRange, Rect,
  NumberSequence, ColorSequence, Font, PhysicalProperties, Tags, Attributes, Content, ContentId.
- Rojo's `NeedsPivotMigration = false` on Model and its subclasses: with it the Subframe place is byte-identical
  (in the spike it was 47 bytes short).
- Not supported yet, reported as an error instead of skipped: `.json` modules, `.model.json`, `.rbxm`/`.rbxmx`
  files, `.csv`, `.toml`, `.yaml`, `syncRules`, Rojo references (`Rojo_Target_*`), and the rarer value types
  (Faces, Axes, Ray, Region3, OptionalCFrame, SharedString, ...). Other unknown files are ignored, as in Rojo.

Code: `src/main.luau` (CLI), `src/lib/`: `project` (project files), `snapshot` (files and project nodes to a
plain instance tree with relevant paths: the same tree `serve` will diff), `values` (value resolution),
`attributes` (binary attribute format), `dom` (snapshot to Lune instances and files), `sourcemap`, `vfs`
(cached folder listings), `glob`, `jsonc`, `path`.

### Parity results
`lune run tests/parity.luau --exe build/umbilical.exe`: 18 checks, all passing.

| Case | Result |
|---|---|
| Subframe place (`default.project.json`, explicit CFrame) | same bytes, 214,886 bytes, 112 instances |
| Subframe model (`model.project.json`) | same bytes, 142,572 bytes, 63 instances |
| Subframe sourcemap: scripts only / `--include-non-scripts` / `--absolute` | same bytes (9,248 / 9,399 / 12,882) |
| Model sourcemap, three modes | same bytes (5,225 / 5,225 / 7,289) |
| Fixture place `tests/fixtures/full` (.rbxl; .rbxlx compared by instance tree) | same bytes, 3,948 bytes, 35 instances |
| Fixture model (.rbxm; .rbxmx by instance tree), 18 attribute types | same bytes, 1,708 bytes |
| Fixture sourcemaps, three modes each | same bytes |

The fixture covers what Subframe does not use: init scripts of each kind, `.lua`, `.txt`, adjacent and folder
meta files, a nested project with `emitLegacyScripts: false` (RunContext scripts), `globIgnorePaths`, an optional
missing `$path`, JSONC, a CRLF script, explicit and ambiguous values of every supported type, attributes and tags.

Mutation checks: turning off the CRLF normalization fails the fixture place and model (the Source difference is
shown); swapping the CFrame rotation id in attributes fails the model (attribute shown). XML files are compared by
instance tree because their referents are random; a byte difference with an identical tree is reported per binary
chunk (`tests/lib/chunks.luau`).

`tests/unit.luau`: 34 checks (glob, paths, JSONC, and the messages for ten user errors).

### Measurements (i7-3770, Windows 10; median of 10 runs after a warm-up, process start included)

| Subframe place | Rojo 7.7.1 | umbilical.exe |
|---|---:|---:|
| `build default.project.json -o place.rbxl` | 97 ms | 105 ms |
| `sourcemap --include-non-scripts -o sourcemap.json` | 99 ms | 94 ms |

- `umbilical.exe` alone (`version`) starts in about 47 ms: that is Lune's start-up, the floor of every command.
- Before the folder-listing cache (`src/lib/vfs.luau`) the build took 126 ms and the sourcemap 139 ms: a Lune
  `fs.isFile` costs about 0.05 ms and a Rojo project asks for about ten missing files per instance (init scripts,
  meta files). Now each folder is listed once.
- `umbilical.exe`: 14.7 MB; darklua bundle 80 KB; `lune run scripts/exe.luau` takes about 0.2 s.

### Findings
- **`lune build` does not follow `require`**: a multi-file program fails at start with "require is not supported
  in this context". `scripts/exe.luau` bundles `src/` with darklua 0.19 (`bundle.require_mode = "path"`, `@lune/*`
  excluded) and compiles the bundle.
- **Lune's `Instance:SetAttribute` stores whole numbers as Int32**: `SetAttribute("a", 2^40)` reads back as 0, and
  `3` is written as a different type than Rojo's Float64. Umbilical writes `AttributesSerialize` itself in Roblox's
  binary attribute format (`src/lib/attributes.luau`), sorted by name, as rbx_types does. A basic CFrame rotation
  id comes from the right and up vectors (matrix columns).
- Rojo stores attributes sorted (BTreeMap), sorts folder entries by bytes, and keeps project children sorted by
  name; Umbilical does the same, so instance order and bytes match.
- Rojo refuses an explicit value whose type does not match the property (`Color3uint8` for `BackgroundColor3`);
  Umbilical converts it (Lune accepts the Color3). Not a parity risk for valid projects.
- Lune's `serde` decompresses LZ4 frames only; Roblox files hold raw LZ4 blocks (the test decoder has its own).
- Types: `luau-lsp analyze --platform=standard` with `.luaurc` aliasing `@lune` to the 0.11.1 typedefs reports no
  errors.

### Not verified
- Opening the built place in Studio: the bytes equal Rojo's, which Subframe opens daily, so this was not repeated.
- Projects outside Subframe and the fixture; non-ASCII file names; symlinks.

## Step 2: `umbilical serve` (2026-12-01, done)

`umbilical serve [PROJECT] [--port N]` (default port 34873, or `servePort`). Protocol: [protocol.md](../reference/protocol.md).

- On every batch of relevant file events (30 ms of quiet, at most 300 ms), the whole project is snapshotted again
  (Subframe: 38 ms median over 20 runs) and diffed against the served tree (`src/lib/tree.luau`): children matched
  by name and class, so a renamed file, a class change, a deleted folder or a branch switch is a plain set of
  removals, additions and property updates. A broken project or meta file sends an `error` and keeps the tree; the
  fix is an ordinary patch.
- Relevant events: a path in some instance's relevant paths (Rojo's list, including meta files that do not exist
  yet), a direct child of such a folder, a `$path` target, or any project file. Others (`.git`, `build/`, ignored
  globs) send nothing.
- File watching: the C# watcher from the spike, now embedded in `src/lib/watcher.luau` and compiled on first use
  with Windows' own `csc.exe` into `%LOCALAPPDATA%\Umbilical\umbilical-watch-<hash>.exe` (174 ms the first time,
  then reused). The release is therefore one executable, not two. Full paths, UTF-8 names, several roots.
- `GET /status` (JSON for agents: revision, clients, acknowledged revisions, apply errors, `inSync`, warnings such as
  a Source of 200,000 characters or more) and `POST /stop`.
- Each client gets `welcome` and a full `sync` on connect, then every `patch`, and acknowledges each one.

### Tests
`lune run tests/serve.luau [--exe build/umbilical.exe]`: starts the server on a copy of the fixture, connects a Lune
client that keeps a mirror of the tree (applying sync and patches as the plugin will), and after each change checks
the mirror against a fresh snapshot of the files. 23 checks, all passing from source and from the exe: edit, add,
add a folder, delete a folder, rename, meta file edit, init script removed (ModuleScript becomes Folder), project
property edit, broken then fixed project file, 41 files replaced at once (branch switch), ignored and unrelated
files send nothing, a second client gets an identical tree, `/status` shows both clients in sync, `/stop` works.

Mutation check: dropping removals from the diff fails 7 checks (the mirror keeps instances the files no longer have).

### Measurements
| | |
|---|---:|
| Patch after a file change (median over 10 changes, includes the 30 ms quiet wait) | 47 ms |
| Branch switch (41 files at once) | 110 to 146 ms |
| Subframe: ready after start (112 instances) | 88 ms |
| Subframe: `umbilical.exe` working set / watcher working set | 18.6 MB / 12.9 MB |
| Subframe: CPU while idle for 10 s | 0 ms measured |
| Watcher: first compile with csc.exe, then start | 174 ms, then 30 to 70 ms |

### Findings
- **Killing a process started through a Rokit shim kills only the shim**: the real `lune.exe` keeps running and
  holds the parent's pipes (a `process.exec` that captures output then never returns). The tests stop the server
  with `POST /stop`.
- A Lune script that errors while a spawned thread still waits on a child's stdout does not exit; fatal errors in
  `serve` call `process.exit`.

### Not verified
- A real Studio client: that is step 3 (the plugin). The protocol was exercised only by the Lune test client.
- A real `git checkout` between branches (simulated by deleting and writing 41 files at once).

## Step 3: Studio plugin v0 (2026-12-01, done)

`plugin/` (built by `plugin.project.json` with Umbilical itself; embedded in the exe; `umbilical plugin install`):
- `init.server.luau`: connects by itself to `ws://127.0.0.1:<port>`, reconnects forever (every 2 s; 10 s after a
  refusal; a connection that does not open in 5 s is retried), applies every message without a prompt, acknowledges
  each revision with the errors it met, works only on local places (`PlaceId 0`) and in edit mode, and shows a
  small widget (toolbar Umbilical > Status: state, project, revision, last errors, port box). A place can pin its
  port with `Workspace.UmbilicalPort`.
- `Apply.luau`: `sync` hydrates the open place (match by name and class, create what is missing, destroy unknown
  children unless the node has ignoreUnknownInstances, services through `GetService`); `patch` removes, adds and
  updates by id; Source through `ScriptEditorService:UpdateSourceAsync` when the script is open in an editor;
  attributes and tags set as whole sets; `reset` reads the default from a fresh instance.
- `Wire.luau`: the wire values to Roblox datatypes.

### Test in a real Studio
`lune run tests/studio.luau [--show] [--exe build/umbilical.exe]` (also `lune run scripts/check.luau --studio`):
builds a test place that differs from the files, installs the plugin, starts `serve` and opens the place in a
hidden Studio through its official CLI with `tests/studio/runner.luau`. For every step the runner waits until the
plugin has acknowledged the revision on the server, then reports what the place holds; the harness compares it with
a fresh snapshot of the files. 13 checks, all passing, from source and from the exe:

| Step | Result |
|---|---|
| First sync fixes the place: missing script created, stale Source replaced, unknown instance in a `$path` folder removed, unknown instance in Workspace kept | ok, 13 to 16 s after Studio starts |
| Edit a script / add a folder with scripts / delete a folder / meta file attributes / project property / init script removed (ModuleScript becomes Folder) | ok, 200 to 400 ms from the file write to the report (harness polling included) |
| Stop the server, change a file, start it again: the plugin reconnects by itself and resyncs | ok, 2.9 s |
| No apply errors acknowledged; Studio closes | ok; whole run about 20 s, Studio peak 2.1 GB |

Mutation check: a plugin that never removes unknown instances fails 8 checks (`Stale` left in Studio).

### Findings
- No HTTP permission prompt appeared, neither in the visible first run nor later: the plugin's WebSocket to
  127.0.0.1 just connected.
- Studio's RunScript CLI mode loads the installed plugins, so a plugin can be tested without a window.
- `BasePart.Color` is stored with 8 bits per channel (0.5 reads back as 127/255) and `GetTags` returns tags sorted;
  the test compares accordingly.

### Not verified
- The widget's look (it is off by default; nothing checks its layout).
- The refusal of a published place (needs a published place open; the check is `game.PlaceId ~= 0`).
- A Subframe-sized sync in Studio (step 5 does it).

## Step 4: release workflow (2026-12-01, done: v0.1.0 published)

- `.github/workflows/ci.yml` (push to main, pull requests; windows-latest): `scripts/check.luau --exe` (Lune
  typedefs, plugin build, format, types of the tool and of the plugin, unit tests, parity with Rojo on the fixture,
  serve end to end; from source and from the exe) and a packaging dry run. Green: run 46784266688.
- `.github/workflows/release.yml`: on a tag `vX.Y.Z` that matches `VERSION` in `src/main.luau`, the same check, then
  `scripts/package.luau` and `gh release create` with `umbilical-X.Y.Z-windows-x86_64.zip` (only `umbilical.exe`,
  which Rokit installs; the C# watcher and the plugin are inside), `Umbilical.rbxm` and `SHA256SUMS`. Run by hand,
  it is a dry run that uploads the files as an artifact. Green: run 46784266062.
- The dry-run artifact, downloaded: checksums OK, 5.6 MB zip, `umbilical.exe version` reports 0.1.0-dev, and it
  builds the Subframe place byte for byte like Rojo.

The CI caught a real race in `serve` (the port opened before a cold watcher, compiling for 1.7 s, was running, so a
change made then was lost): the watcher now starts first and one snapshot follows it.

### First release
The repository was made public (so Rokit and Subframe's CI download releases without a token) and v0.1.0 was
published by the workflow: https://github.com/arthurffht/umbilical/releases/tag/v0.1.0 (zip 5,570,283 bytes,
`Umbilical.rbxm`, `SHA256SUMS`). In a clean folder, `rokit trust arthurffht/umbilical` (once, as for any new tool)
and `rokit install` installed it; that `umbilical` reports 0.1.0 and builds the Subframe place byte for byte like
Rojo.

To release: bump `VERSION` in `src/main.luau` (and in `plugin/init.server.luau`), commit, push a tag `vX.Y.Z`.

## Step 5: Subframe switches to Umbilical (2026-12-01, done: merged)

https://github.com/arthurffht/subframe/pull/8 (issue #7): `rokit.toml` pins `arthurffht/umbilical@0.1.1`; build,
check (sourcemap), test and studio scripts call `umbilical`; docs updated (port 34873, `/status`, trap T-026 gone).

Verified with the Rokit-installed 0.1.1:
- Subframe `lune run check`: OK. `lune run test --bench DriveBench`: 51 specs passed, DriveBench ok (hidden Studio).
- `lune run build`: `Subframe-dev.rbxm` and `Subframe-prod.rbxm` (the darklua copy with absolute `$path`s) are
  byte-identical to Rojo 7.7.1's.
- `lune run tests/studio.luau --exe <released exe> --project ../subframe/default.project.json`: a copy of Subframe
  synced in a real hidden Studio (first sync fixes a place with a missing module, a stale Source and an unknown
  instance; then an edit, an added and a deleted script); no apply errors.

Found on the way and fixed in 0.1.1: Studio plugins can neither set nor read `NotScriptable` properties (Subframe's
`Workspace.UseFixedSimulation`, `NextGenerationReplication`, `PlayerScriptsUseInputActionSystem`); the server no
longer sends them (the built place carries them) and reports a change to one in `/status` (`rebuildNeeded`).

The user tried `lune run studio` in their own Studio; the pull request was squash-merged (db7d5c2) and closed #7.
Then, at the user's request, the Rojo fork was retired: the parity gate now uses upstream `rojo-rbx/rojo@7.7.1`
(parity still byte-identical), and the `arthurffht/rojo` repository, its local clone and its Studio plugin
(`RojoManagedPlugin.rbxm`) were deleted. Phase 2 is done.
