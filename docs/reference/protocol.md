# Umbilical sync protocol, version 1

How `umbilical serve` (src/serve.luau) and a client (the Studio plugin, or `tests/serve.luau`) talk. One WebSocket
on `ws://127.0.0.1:<port>` (default 34873, or the project's `servePort`), JSON text frames, one message per frame,
each an object with a `type`.

## The Studio plugin
`umbilical plugin install` writes `Umbilical.rbxm` to `%LOCALAPPDATA%\Roblox\Plugins\` and installs the Dark and Light
Bayonet icons into Studio's `content\textures\Umbilical\icon-{dark,light}.png`. It connects to port 34873, or the
port typed in its widget, or, first of all, the port a place pins with the Workspace attribute `UmbilicalPort` (a number; set it in the project with
`$attributes`), so a test place and your own place never sync from the same server. It only syncs local places
(`game.PlaceId == 0`) and only in Edit mode.

## Connection
1. The client connects and sends `hello`.
2. The server answers `welcome` or sends `refused` and closes. If `hello.capabilities` includes `"confirm"`,
   the server waits for `start` before sending `sync` (the whole tree). Otherwise it sends `sync` right after `welcome`.
3. From then on the server sends `patch` after every change on disk, `sync` when the root itself changed, and
   `error` when the project cannot be read (the tree stays as it was; the next good change is an ordinary patch,
   or an empty `patch` with a new `revision` when a broken edit is reverted with no tree changes so clients clear
   their error state).
4. The client answers every `sync` and `patch` with `ack`, streams Studio output via `logs`, and answers server
   `request` RPCs (`tree`, `eval`, `playtest`) with `response`.

A client that loses the connection reconnects and gets a fresh `sync`. While waiting for `start`, the server ignores
other client messages, sends no `sync`, `patch`, `request` or `error`, and omits the client from `/status`. The client
can close the connection instead of sending `start`.

### Security
- HTTP endpoints reject any request carrying an `Origin` header (`403`), any `Host` other than `127.0.0.1:<port>`,
  `localhost:<port>`, `127.0.0.1`, or `localhost` (`403`, mitigating DNS rebinding; Lune's `net.request` omits
  the port in `Host`), and any `POST` without `Content-Type: application/json` (`415`).
- WebSocket handshake limitation (Lune 0.11.1): `net.serve`'s `handleWebSocket` callback receives only a
  `WebSocket` (`closeCode`, `close`, `send`, `next`) with no access to the HTTP upgrade request headers
  (`Origin`, `Host`). Consequently, `umbilical serve` cannot enforce the same `Origin`/`Host` check on WebSocket
  upgrades under Lune 0.11.1. Proposed fix: expose upgrade request headers (or a `handleUpgrade` hook) in Lune's
  `net.serve`, or handle the HTTP/WebSocket upgrade in Luau/`umbilical-native` and reject upgrades with an
  `Origin` header or non-loopback `Host` (without requiring local file tokens, which the Studio plugin cannot read).

## Client to server

```json
{ "type": "hello", "protocol": 1, "client": "umbilical-plugin 0.5.0", "placeId": 0, "placeName": "Place1", "capabilities": ["confirm"] }
```
`placeId` is checked against the project's `servePlaceIds` and `blockedPlaceIds` when they are set.
The optional `"confirm"` capability requests a pause between `welcome` and `sync`.

```json
{ "type": "start" }
```
Starts sync after a `welcome` when the client requested `"confirm"`. The server ignores `start` from other clients.

```json
{ "type": "ack", "revision": 7, "errors": ["game.Workspace.Part: cannot set Size: ..."] }
```
`errors` lists what could not be applied (empty when all went well). The server shows it in its log and in
`GET /status`, so an agent can tell whether Studio matches the files. Apply errors stay recorded on the client
(`inSync: false`) across subsequent clean `patch` acks until a full `sync` sent after the error is acknowledged
cleanly.

```json
{
  "type": "logs",
  "entries": [
    { "time": 1733100000.123, "level": "output", "message": "hello from Studio" }
  ]
}
```
Batched `LogService.MessageOut` entries (`output`, `info`, `warning`, `error`), stored in the server's ring buffer
(2,000 entries) with monotonically increasing `seq` numbers.

```json
{ "type": "response", "id": "req-1", "ok": true, "result": { ... } }
{ "type": "response", "id": "req-1", "ok": false, "error": "..." }
```
Answer to a server `request`.

## Server to client

```json
{ "type": "welcome", "protocol": 1, "server": "umbilical 0.5.0", "project": "Subframe", "projectId": "9f2cbe3c0530795354034b05af589810", "clientId": 1, "mount": "game" }
{ "type": "refused", "reason": "place 123 is not in servePlaceIds of Subframe" }
{ "type": "error", "message": "default.project.json: invalid JSON: ..." }
{ "type": "request", "id": "req-1", "action": "tree" | "eval" | "playtest", "params": { ... } }
```

`mount` in `welcome` is `"game"` when the project root is a `DataModel`, or `"ServerStorage"` when serving a model project (any other root class). Protocol version stays `1`.

`roots` in `welcome` lists, sorted, the top-level instances the project writes to: the services under its
`DataModel`, or `["ServerStorage"]` for a model project. A plugin that asked for `confirm` fingerprints them
before sending `start` ([remembered sync](../engineering/pairing.md)).

`projectId` is a random identifier represented by 32 lowercase hex characters. It is saved by absolute project file
path in the user's `projects.json` registry, so it survives a server restart and a copy of the checkout gets its own ID.
The registry lives beside the native helper cache on each OS. `UMBILICAL_DATA_DIR` overrides its location to
`$UMBILICAL_DATA_DIR/Umbilical/projects.json`.

### sync
```json
{ "type": "sync", "revision": 1, "root": <node> }
```
A node:
```json
{
  "id": "12",
  "name": "Codec",
  "className": "ModuleScript",
  "properties": { "Source": { "String": "return {}\n" } },
  "children": [ <node>, ... ],
  "ignoreUnknownInstances": true
}
```
- When `mount` is `"game"`, the root is the `DataModel` (`game`); its children with a service class are services (`game:GetService`).
- When `mount` is `"ServerStorage"`, the client mounts the root instance under `ServerStorage` (creating or replacing any existing child with the root's name) and applies patches to and below it.
- Ids are strings, unique for the session, and stay the same for an instance as long as it keeps its name, class
  and parent.
- `ignoreUnknownInstances` (only present when true) means: keep instances found in Studio that the tree does not
  list (project nodes without `$path` have it, as in Rojo). Otherwise the client removes them.
- Properties not listed keep their default value. Properties a plugin cannot set (`NotScriptable` in the reflection
  database, e.g. `Workspace.UseFixedSimulation`) are never sent: the place file built from the project carries them.
  When one changes in the files, the server logs it and lists it in `GET /status` under `rebuildNeeded`.

### patch
```json
{
  "type": "patch",
  "revision": 8,
  "removed": ["40", "41"],
  "added": [{ "parentId": "12", "node": <node> }],
  "updated": [{ "id": "7", "changed": { "Source": { "String": "..." } }, "reset": ["Value"] }]
}
```
Apply in this order: `removed` (destroy the instance and its descendants), `added` (create the subtree under the
parent), `updated` (set `changed`; put each property in `reset` back to its default). A renamed file or a class
change is a removal plus an addition.

## Values
One key naming the type:

| Wire | Value |
|---|---|
| `{ "String": "x" }`, `{ "Bool": true }`, `{ "Number": 1.5 }` | string, boolean, number |
| `{ "Enum": ["Material", "Neon"] }` | `Enum.Material.Neon` |
| `{ "Vector2": [x, y] }`, `{ "Vector3": [x, y, z] }`, `Vector2int16`, `Vector3int16` | vectors |
| `{ "Color3": [r, g, b] }` | `Color3.new(r, g, b)` (0 to 1) |
| `{ "CFrame": [x, y, z, r00, r01, r02, r10, r11, r12, r20, r21, r22] }` | `CFrame.new(...)` |
| `{ "UDim": [scale, offset] }`, `{ "UDim2": [xScale, xOffset, yScale, yOffset] }` | UDim, UDim2 |
| `{ "NumberRange": [min, max] }`, `{ "Rect": [minX, minY, maxX, maxY] }` | NumberRange, Rect |
| `{ "BrickColor": 194 }` | `BrickColor.new(194)` |
| `{ "NumberSequence": [[time, value, envelope], ...] }` | NumberSequence |
| `{ "ColorSequence": [[time, r, g, b], ...] }` | ColorSequence |
| `{ "Font": [family, "Bold", "Italic"] }` | `Font.new(family, Enum.FontWeight.Bold, Enum.FontStyle.Italic)` |
| `{ "PhysicalProperties": [density, friction, elasticity, frictionWeight, elasticityWeight] }` | PhysicalProperties |
| `{ "Content": "rbxassetid://1" }` | Content from a URI |
| `{ "Axes": ["X", "Y", "Z"] }` | `Axes.new(Enum.Axis.X, ...)` |
| `{ "Faces": ["Right", "Top", "Back", "Left", "Bottom", "Front"] }` | `Faces.new(Enum.NormalId.Right, ...)` |
| `{ "Ray": [ox, oy, oz, dx, dy, dz] }` | `Ray.new(Vector3.new(ox, oy, oz), Vector3.new(dx, dy, dz))` |
| `{ "Ref": "<id>" }` | instance with tree id `<id>` (`null` for none; `reset` clears it). Applied after all instances in a `sync` or `patch` exist. |
| `{ "Attributes": { "name": <value>, ... } }` | the property `Attributes`: the instance's whole attribute set |
| `{ "Tags": ["a", "b"] }` | the property `Tags`: the instance's whole tag set |

Non-finite numbers (`inf`, `-inf`, `nan`) in any value type (`Number`, vectors, `Color3`, `CFrame`, `UDim`, `UDim2`,
`NumberRange`, `Rect`, `NumberSequence`, `ColorSequence`, `PhysicalProperties`, `Ray`, and `Attributes`) are
encoded as the sentinel strings `"inf"`, `"-inf"`, and `"nan"` (because JSON has no infinity or NaN literals and
`serde` encodes them as `null`).

## HTTP API for agents and CLI
All endpoints listen on `http://127.0.0.1:<port>` (and require no `Origin` header, a loopback `Host`, and
`Content-Type: application/json` on `POST`):

- `GET /status` (or `GET /`): JSON with project, `projectId`, revision, instance count, watched folders, last project error,
  warnings (e.g. a `Source` >= 200,000 characters), `rebuildNeeded`, `logsCount`, `lastLogSeq`, and each client with
  its acknowledged revision, apply errors and `inSync`.
- `POST /sync/wait`: body `{ "timeout": 15, "clientId": null }`. Waits until no snapshot is pending and a connected
  client has acknowledged the latest revision; returns `{ "ok": true, "status": ... }`, `409` if `lastError` is set
  or the client has apply errors, or `504` on timeout.
- `GET /logs`: query params `since` (seq), `level` (comma-separated: `output,info,warning,error`), `contains`
  (case-insensitive substring), `limit` (default 200, max 2000), `clientId`. Returns `{ "seq", "total", "entries" }`.
- `POST /logs/clear`: clears buffered logs.
- `POST /tree`: body `{ "path": "game", "depth": 3, "maxNodes": 200, "includeProperties": false, "clientId": null }`.
  Inspects the live Studio DataModel via the plugin.
- `POST /eval`: body `{ "code": "return 1 + 1", "timeout": 30, "clientId": null }`. Runs Luau in Studio's Edit mode
  and returns `{ "ok": true, "result": { "value": ..., "output": [...], "seconds": ... } }`.
- `POST /playtest`: body `{ "args": { ... }, "timeout": 180, "retries": 3, "clientId": null }`. Runs
  `StudioTestService:ExecutePlayModeAsync(args)` in the connected Studio and returns its result plus logs emitted
  during the playtest.
- `POST /stop`: stops the server (exit code 0). Scripts and agents use it to stop a server they did not start, or one
  started through a Rokit shim, whose kill does not reach the real process.
