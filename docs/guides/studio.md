# Sync with Roblox Studio

## Start and stop a sync session

Keep `umbilical serve` running in one terminal from your project folder. The
Studio plugin connects automatically without a permission prompt in a local
place. In a published place it asks first: **Sync once** or **Always for this place**.

```bash
umbilical serve
```

Run these commands from a second terminal in the same project folder.

```bash
umbilical status
umbilical status --wait
umbilical logs -f
umbilical logs --level warning,error --contains wheel
umbilical eval "return #workspace:GetChildren()"
```

`status --wait` waits for Studio to acknowledge the latest revision.
`logs -f` follows Studio Output from `LogService.MessageOut`, with level
and text filters. `eval` runs Luau in Edit mode without opening the Command
Bar. It compiles snippets in a temporary, unparented `ModuleScript` and
destroys it immediately after use. It works without `LoadStringEnabled`.

Press Ctrl+C in the server terminal to stop syncing. For a background
server, run `umbilical stop`. This works with Rokit's shims on Windows.
For test runs and Play Solo, see the [testing guide](testing.md).

## How it works

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../../assets/readme/flow-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="../../assets/readme/flow-light.svg" />
  <img alt="Your project's files go to umbilical serve, which patches Roblox Studio through the Umbilical plugin and gets acknowledgements and logs back. AI agents reach the server through umbilical mcp, the terminal through HTTP, and umbilical test --hidden starts a hidden Studio." src="../../assets/readme/flow-dark.svg" width="100%" />
</picture>

`umbilical serve` watches your files with `umbilical-native` (Zig on Windows
and Linux, Swift on macOS). It uses no CPU while idle. On each batch of saves,
it re-snapshots what changed, diffs the whole tree and sends the plugin a patch
over a WebSocket on `127.0.0.1`. The plugin acknowledges every revision, so
`umbilical status --wait` and MCP clients know when Studio has your latest save.

Rojo can leave stale instances after a Git branch switch, a folder deletion or
when a folder becomes an `init.luau` module. Umbilical's snapshot and tree diff
handle those changes as ordinary patches. The measured re-snapshot took about
38 ms. See the [sync benchmarks](../start/migrate-from-rojo.md#benchmarks) for
end-to-end results.

## The Studio panel

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../../assets/readme/plugin-dark.png" />
  <source media="(prefers-color-scheme: light)" srcset="../../assets/readme/plugin-light.png" />
  <img alt="The Umbilical panel at four sizes: a narrow sidebar showing an apply error, a floating panel with live activity, a short strip while sync is paused, and a wide bottom dock with the history of each revision." src="../../assets/readme/plugin-dark.png" width="100%" />
</picture>

- The header shows the project and its state, such as `In sync · r42`,
  `Paused · 2 pending` or `Sync error`. Use the controls beside it to pause,
  resume or reconnect.
- The callout below the header offers the action for the current state.
  Use **Sync once** or **Always for this place** in a published place, **Resume** while paused,
  **Retry** when no server answers and **Details** for errors.
- Below 250 px wide, tabs become icons and timestamps disappear. Below
  300 px tall, the panel shows status and details only. At 520 px wide
  and above, the details sit beside the feed.
- **Activity** shows each sync and its time. **History** lists the last
  20 revisions and their changed paths. **Errors** shows apply and
  project errors. Click an instance error to select it in Explorer.
- The panel uses BuilderSans, BuilderIcons with tooltips and colors
  derived from the active Dark or Light Studio theme. A `StyleSheet`
  defines design tokens and rules, including hover and press transitions.
  A `StyleQuery` controls layouts, and redraws are batched for the active tab.

## Published places and connection settings

Sync pauses during a running playtest. In a published place the plugin
connects but applies nothing until you answer. Files take precedence over
edits in Studio.

- **Sync once** syncs for this session, from this project checkout only.
- **Always for this place** also remembers the place on this device. Later
  sessions sync with no click while the same checkout serves it and nobody
  else changed the place: another checkout on the port, a teammate's
  publish or an edit made in Studio after the last sync makes the plugin ask
  again. **Forget place**, at the bottom of the panel, removes the memory.

The memory lives in the plugin's settings on this device, never in the
place. A server older than 0.7 cannot be remembered and asks every session.
See [the design](../engineering/pairing.md) for the exact rules.

To restrict which places can connect, list allowed place IDs in
`servePlaceIds` or forbidden IDs in `blockedPlaceIds` in the project file.
**Refused by server** means the place ID is absent from a configured
`servePlaceIds` list or present in `blockedPlaceIds`.

The plugin remembers its port per place. For two projects at once, set a
different `servePort` in each `default.project.json` or pass `--port <PORT>`
when starting each server. Set the Workspace attribute `UmbilicalPort` in
each place to its server's port. Set `UmbilicalDisableSync = true` in Workspace
to keep a place out of sync.

If the plugin looks out of date after an upgrade, see the
[update instructions](../start/install.md#update).

## Watch builds and sourcemaps

`serve` keeps `sourcemap.json` current for luau-lsp and mounts model projects
under `ServerStorage`. For builds without a Studio connection, run
`umbilical build -o build/Dev.rbxl --watch` to rebuild on each relevant save.
If you are developing a Studio plugin, `umbilical build --plugin MyPlugin.rbxm --watch`
writes the model into Studio's Plugins folder.

While `serve`, `build --watch` or `sourcemap --watch` runs, the Umbilical
icon in the notification area (Windows) or menu bar (macOS, experimental)
shows its state. Amber means `serve` is waiting for Studio. Blue means
syncing or building. Red means an error. The icon has no mark when all is well.

The tooltip shows the project, port, connected Studios and revision. The menu
opens the project folder or your editor, copies the port and stops the command.
Use `--notify` for a notification when the project breaks and when it builds
again. Use `--no-tray` or `UMBILICAL_NO_TRAY=1` to turn the icon off. CI and
SSH sessions run without the icon. A missing icon never stops the command.
