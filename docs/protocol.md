# Umbilical sync protocol, version 1

How `umbilical serve` (src/serve.luau) and a client (the Studio plugin, or `tests/serve.luau`) talk. One WebSocket
on `ws://127.0.0.1:<port>` (default 34873, or the project's `servePort`), JSON text frames, one message per frame,
each an object with a `type`.

## The Studio plugin
`umbilical plugin install` writes it to `%LOCALAPPDATA%RobloxPluginsMBILICAL.RBXM`. IT CONNECTS TO PORT 34873, OR THE
PORT TYPED IN ITS WIDGET, OR, FIRST OF ALL, THE PORT A PLACE PINS WITH THE WORKSPACE ATTRIBUTE `UMBILICALPORT` (A
NUMBER; SET IT IN THE PROJECT WITH `$ATTRIBUTES`), SO A TEST PLACE AND YOUR OWN PLACE NEVER SYNC FROM THE SAME
SERVER. IT ONLY SYNCS LOCAL PLACES (`GAME.PLACEID == 0`) AND ONLY IN EDIT MODE.

## CONNECTION
1. The client connects and sends `hello`.
2. The server answers `welcome` then `sync` (the whole tree), or `refused` and closes.
3. From then on the server sends `patch` after every change on disk, `sync` when the root itself changed, and
   `error` when the project cannot be read (the tree stays as it was; the next good change is an ordinary patch).
4. The client answers every `sync` and `patch` with `ack`.

The server never asks for anything; a client that loses the connection reconnects and gets a fresh `sync`.

## Client to server

```json
{ "type": "hello", "protocol": 1, "client": "umbilical-plugin 0.1.0", "placeId": 0, "placeName": "Place1" }
```
`placeId` is checked against the project's `servePlaceIds` and `blockedPlaceIds` when they are set.

```json
{ "type": "ack", "revision": 7, "errors": ["game.Workspace.Part: cannot set Size: ..."] }
```
`errors` lists what could not be applied (empty when all went well). The server shows it in its log and in
`GET /status`, so an agent can tell whether Studio matches the files.

## Server to client

```json
{ "type": "welcome", "protocol": 1, "server": "umbilical 0.1.0", "project": "Subframe", "clientId": 1 }
{ "type": "refused", "reason": "place 123 is not in servePlaceIds of Subframe" }
{ "type": "error", "message": "default.project.json: invalid JSON: ..." }
```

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
- The root is the DataModel (`game`); its children with a service class are services (`game:GetService`).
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
| `{ "Attributes": { "name": <value>, ... } }` | the property `Attributes`: the instance's whole attribute set |
| `{ "Tags": ["a", "b"] }` | the property `Tags`: the instance's whole tag set |

## Status for agents
`GET http://127.0.0.1:<port>/status` returns JSON: project, revision, instance count, watched folders, the last
project error, warnings (for example a `Source` of 200,000 characters or more, which Studio refuses), and each
client with its acknowledged revision, its apply errors and `inSync`.

`POST http://127.0.0.1:<port>/stop` stops the server (exit code 0). Scripts and agents use it to stop a server they
did not start, or one started through a Rokit shim, whose kill does not reach the real process.
