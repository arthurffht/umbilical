## Facts learned (do not rediscover)
- Studio refuses a script `Source` of 200,000 characters or more.
- `BasePart.Position` is not serialized (Rojo and Lune): use `CFrame`.
- `HttpService:CreateWebStreamClient(Enum.WebStreamClientType.WebSocket, { Url = "ws://127.0.0.1:PORT" })` works in
  Studio (at most 4 clients); a plugin will probably get a one-time HTTP permission prompt for 127.0.0.1.
- Lune: `stdio.readLine()` returns `""` at end of input; `ws:next()` returns nil once closed; `ServeHandle:stop()`;
  no file watching API (hence the native helper); `lune build` makes a 14.6 MB standalone exe.
- A hidden or unfocused Studio throttles itself unless `StudioDelayRenderThrottleOnFocusLoss` is set in
  `ClientSettings/ClientAppSettings.json` (Subframe's `.lune/test.luau` writes it).
- A `lune build` executable is Lune's PE image followed by the payload (found from the end of the file, `cr3sc3nt`
  magic). Updating Windows resources drops the payload: `scripts/exe.luau` splits it off and appends it again.
- Artwork changes (`assets/*.svg`) need `lune run scripts/icons.luau`; `check.luau` fails while
  `assets/generated/` is stale.
- `lune build` does not follow `require` ("require is not supported in this context"): bundle with darklua first
  (`scripts/exe.luau`, `.darklua.json`).
- Lune's `Instance:SetAttribute` stores whole numbers as Int32 (`2^40` reads back as 0): builds write
  `AttributesSerialize` themselves (`src/lib/attributes.luau`).
- A Lune `fs` call costs about 0.05 ms; list each folder once (`src/lib/vfs.luau`) instead of probing files.
- Lune's `serde` decompresses LZ4 frames only; Roblox files use raw LZ4 blocks (`tests/lib/chunks.luau`).
- Killing a child started through a Rokit shim (`lune`, `rojo`) kills only the shim; the real process keeps the
  pipes open. Stop `umbilical serve` with `POST http://127.0.0.1:<port>/stop`.
- Studio's RunScript CLI mode loads installed plugins, and the plugin's WebSocket to 127.0.0.1 needed no permission
  prompt: `tests/studio.luau` tests the plugin in a hidden Studio. A place pins its server port with the Workspace
  attribute `UmbilicalPort`, so tests never sync into a Studio you have open.

- Lune's property setter quantizes `Vector3` and `CFrame` values to 1/65536 (`0.123456789` reads back as
  `0.123458862`, `1e-6` as 0); other types keep full f32 precision. `src/lib/dom.luau` creates such instances through
  `roblox.deserializeModel` of a small XML document to keep Rojo's exact bytes.
- Rojo's and Lune's XML output (`.rbxlx`/`.rbxmx`) use sequential referents, so equal builds give equal bytes; Lune's
  XML reader rejects control characters such as U+0010 that Rojo writes in scripts.
- Parallel worktrees run the same tests at once: never hard-code a port in a test (tests/serve.luau picks a free one).
- The parity gate's `--corpus` fetches 8 projects into `build/corpus/` (first run about 3 minutes, then cached).
- Lune's `deserializeModel` recognises XML only when the text starts with `<roblox`: strip a BOM, `<?xml ...?>` and
  comments first (`src/lib/middleware/rbxm.luau`). It cannot decode TweenInfo (0x24) or InstanceHandle (0x25)
  attributes: `GetAttributes()` is then empty, and builds keep the raw bytes.
- Lune's `process.exec`/`process.create` do not pass on changes made to `process.env` at run time: give them
  `{ env = ... }`. `process.exec` with `stdio.stdin` sometimes gives the child no input while other processes run
  (11 of 40 calls): use `process.create`, `stdin:write`, `stdin:close`.
- A Lune property read costs about 3.3 µs, 18 µs when it fails (no default value): read defaults once per class
  (`src/lib/tree.luau`).
- Roblox UI styling (plugin/UI.luau): a property set from code wins over every StyleRule, and reading a property
  returns that value, not the styled one: never set a styled property from code, and read styled values with
  `GetStyled`. The descendant selector is `>>` (a space does not work). A StyleQuery tests the AbsoluteSize of its
  parent; `MaxSize` is strict, `MinSize` inclusive.
- A wrapped TextLabel with AutomaticSize Y stays one line high inside a horizontal UIListLayout whose frame has a
  scale width, and a ScrollingFrame's UIPadding moves scale-sized children without narrowing them (measured in a
  hidden Studio): plugin/UI.luau places such rows by hand and pads the lists, not the ScrollingFrame.
- From a RunScript script in a visible Studio, setting `settings().Studio.Theme` or calling `CaptureFocus` crashes
  Studio ("HardAssert (UIContext::requireUIContext not on UI thread)"); setting the theme would also change your
  preference. The panel's `TestTheme` and `TestPort` attributes stand in for them.
- Floating plugin widgets are top-level windows without a title (Qtitan): `scripts/screenshots.luau` finds the
  panel's window by hiding and showing the widget. A parked, unfocused Studio sometimes keeps showing the panel as
  it was, even after a resize: `scripts/capture-window.ps1 -Expect` checks the theme and captures again.
- On GitHub's windows-11-arm runner Rokit and Lune are x64 builds run emulated (`process.arch` is x86_64): the
  workflows set `UMBILICAL_TARGET=windows-aarch64`, and `platform.target()`, Zig and `lune build --target` follow it.
