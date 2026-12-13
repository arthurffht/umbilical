# Remembered sync for published places

Status: design, 13 December 2026. Implements step 2 of [Remove repeated clicks safely](adoption.md#remove-repeated-clicks-safely).

## Problem

A published (cloud) place syncs only after **Enable sync** is clicked, and the choice lasts one Studio session
(`publishedConfirmed` in `plugin/init.server.luau`). A creator who reopens their development place every day clicks
it every day. The click exists for a good reason: a sync writes files over edits made in Studio, and the plugin
cannot tell today which project is on the other end of the port.

Two facts of the current protocol shape the design:

- The server sends `welcome` and the full `sync` right after `hello`. A plugin that only wants to learn who is
  serving cannot do so without receiving (and being expected to apply) a sync.
- The server's only identity is its port and `project.name`. Another checkout of the same project on the same port
  looks identical.

## Design

### 1. A project identity

`umbilical serve` gives each project checkout a random 128-bit `projectId` (hex), stored outside the project in
`<data dir>/Umbilical/projects.json`, keyed by the absolute path of the project file. The same checkout keeps its id
across restarts; a copy, a second worktree or another project gets a new one. Nothing is written into the project
folder, so cloning or copying a project never copies its identity. Deleting the file only costs one confirmation.

`welcome` gains `projectId` (and keeps `project`, the display name).

### 2. Handshake before sync

A plugin that sends the capability `"confirm"` in `hello` gets `welcome` and then nothing until it sends
`{ "type": "start" }`. It may instead close the socket. Older plugins, which do not send the capability, keep
today's behaviour, so the protocol stays at version 1. The server ignores `start` from a client that did not ask
for `confirm`, and refuses patches, requests and acks before `start`.

Local places (`PlaceId == 0`) skip the handshake as today: the plugin sends `start` at once.

### 3. Remembering a place

In a published place the panel shows the project, the place and one choice:

| Button | Effect |
| --- | --- |
| **Sync once** (default) | Today's Enable sync: this session only. |
| **Always for this place** | Sync now and remember the binding on this device. |
| Cancel | Close the socket; stay disconnected. |

The binding is stored with `plugin:SetSetting("TrustedPlaces")`, on this device only, never as an attribute or
anything else saved into the place. Its key is `GameId:PlaceId`; its value:

```json
{ "projectId": "9f2c…", "project": "Subframe", "savedAt": 1765650000, "openDigest": "a41f09c2", "lastDigest": "07be5d13", "roots": ["ReplicatedStorage", "ServerScriptService"] }
```

### 4. Resuming without a click

When a published place opens, the plugin connects with `confirm` and receives `welcome`. It sends `start` without
asking only if all of these hold:

1. A binding exists for `GameId:PlaceId`.
2. `welcome.projectId` equals the binding's `projectId`.
3. The project's `servePlaceIds`/`blockedPlaceIds` accept the place (the server already refuses otherwise).
4. Nobody else changed the place: the digest of the scripts under the binding's `roots`, taken as the place opens and
   before any sync, equals one of the two digests stored last session (below).

Otherwise it falls back to the choice in section 3 and says why in one line: *another project or checkout*,
*Studio content changed since the last sync*, or *no record of the last sync*.

What a sync writes into a published place reaches the cloud only when the user publishes. So on reopening, the place
holds either what it held when the last session opened (nothing was published) or what that session ended with (the
user published it). The binding keeps both:

- `openDigest`: the digest as the place opened, before the sync.
- `lastDigest`: the digest after the last acknowledged sync, refreshed at most every 5 s while syncing and when sync
  is paused or the plugin unloads.

A match with either one means nobody else changed the place. A teammate's publish, an edit in Studio after the last
sync, or a publish halfway through a session matches neither, and the user is asked. A binding without digests (a
crash before the first refresh) also asks.

The digest is a 32-bit FNV-1a hash, computed with the `buffer` library over the full name and `Source` of every
`LuaSourceContainer` under `roots`, in a stable order. It detects changes, not tampering.

Open questions, to measure before building on them:

- The hash's cost on a large place (target: under 100 ms for 2 MB of source in Studio).
- How much work `plugin.Unloading` may do when Studio closes; the 5 s refresh is the fallback.
- Team Create places: script drafts and collaborators' live edits make the digest unreliable. Until it is tested,
  a Team Create place always asks.

### 5. Forgetting

The panel's details list remembered places for the current place with **Forget**. `umbilical doctor` does not
see plugin settings, so the panel is the only place to revoke; the plan's "Forget device" is the same action.

## What this does not do

- It does not preview the adds, edits and deletes of the first sync (a later step: it needs the plugin to send
  per-script digests so the server can compare them with the files).
- It does not merge Studio edits into files. A changed place is detected and asked about, never merged.
- It does not protect against a hostile local process: anything that can run as the user can also edit the plugin
  settings or the files. The threat is mistakes: the wrong checkout, the wrong place, a teammate's publish.

## Tests

`tests/serve.luau` (no Studio):

- `welcome` carries a `projectId`; it is the same after a server restart and differs for a copy of the project.
- With `confirm`, no `sync` arrives before `start`; a `patch` or `ack` before `start` is refused; after `start` the
  full sync arrives and later patches follow.
- Without `confirm`, behaviour is unchanged (existing tests).

`tests/studio.luau` (hidden Studio, a disposable place file with a nonzero PlaceId is not possible offline, so the
plugin's decision function is unit-tested with explicit `placeId`, `binding`, `welcome` and `digest` inputs):

- Reopen a remembered place three times: zero prompts.
- Reopen after syncing without publishing (matches `openDigest`) and after publishing the synced state (matches
  `lastDigest`): zero prompts.
- Changed `projectId` (another checkout on the same port), changed PlaceId, a digest matching neither, missing
  digests, forgotten binding: each asks, and no `start` is sent before the answer.
- Cancel: zero writes.
