# Phase 5: bug hunt (2026-12-02)

A read-only review of the whole code base at `dfd9c6b` (Claude Sonnet), with reproductions in a real hidden Studio
("Studio"), from the command line ("Lune") or by reading only ("code"). Each finding is fixed in a batch and gets a
test; the Status column records which.

Batches: **A** parsers, paths and CLI (no overlap with the running native, speed and plugin work); **plugin task**
the plugin-only findings, added to the running plugin work; **B** serve, wire and
watcher robustness on the server side (after the native helper, speed and plugin branches merge).

| # | Sev | Finding | Where | Repro | Batch | Status |
|---|---|---|---|---|---|---|
| 1 | High | Port change and Reconnect never reconnect: `forceReconnect()` only calls `socket:Close()`, and `WebStreamClient:Close()` fires neither `Closed` nor `Error` in Studio, so `connectOnce` waits forever. With no socket yet, a change waits up to ~7 s. Fix: a generation counter the loop checks; skip the retry delay. | `plugin/init.server.luau` (forceReconnect, connectOnce) | Studio | plugin task | |
| 2 | High | Any web page can drive the server: no Origin, Host or content-type check. A `text/plain` POST to `/eval` from `Origin: https://evil.example` runs Luau in Studio (no CORS preflight); `/stop` is open; a WebSocket `hello` gets the whole source tree. Fix: reject requests carrying `Origin`, reject a foreign `Host` (DNS rebinding), require `application/json` on POST. | `src/serve.luau` (HTTP routes, WebSocket hello) | Lune | B | |
| 3 | High | Non-finite numbers become 0 in Studio: `serde` encodes `inf`/`nan` as `null` (`BodyVelocity.MaxForce = inf` arrives as `0,0,0`, with `inSync=true`). Fix: sentinel strings on the wire, decoded by the plugin; document in `docs/protocol.md`. | `src/lib/wire.luau`, `plugin/Wire.luau` | Studio | B | |
| 4 | High | One non-UTF-8 string kills `serve`: `serde.encode` throws in `broadcast`. `writeSourcemap` and `tree.update` are outside any `pcall`. `build` prints a traceback where Rojo reports a UTF-8 error. Fix: validate UTF-8 in the Text middleware, `pcall` the whole resnapshot into `lastError`. | `src/serve.luau` (broadcast), `src/lib/snapshot.luau` (Text) | Lune | B | |
| 5 | High | `/sync/wait` answers `ok=true` with a broken project or after apply errors, so `test --open` can pass against stale code and `status --wait` prints "in sync". Fix: fail when `lastError` is set or the client reported errors. | `src/serve.luau` (/sync/wait) | Lune | B | |
| 6 | High | Removing and restoring a service leaves stale code: removal tries to destroy the service ("Parent property is locked"), restore tries to create a StarterPlayerScripts and fails. Fix: hydrate existing services and non-creatable singletons on add; on removal clear their managed children. | `plugin/Apply.luau` | Studio | plugin task | |
| 7 | Med | A fix inside a new folder is ignored until an unrelated change: the failed snapshot never made the folder relevant. Same in `build --watch` and `sourcemap --watch`. Fix: while in an error state every event under the roots is relevant. | `src/lib/watcher.luau` | Lune | B | |
| 8 | Med | An external `$path` added while serving is never watched: roots are computed once. Fix: recompute roots after each snapshot, restart the watcher when they change. | `src/serve.luau` | Lune | B | |
| 9 | Med | An optional external `$path` whose parent is missing stops the watcher ("the file watcher stopped"). Fix: watch the nearest existing ancestor or skip the root. | `src/lib/watcher.luau` | Lune | B | |
| 10 | Med | The plugin's project-error banner survives a revert: `lastError` clears but the empty patch is not sent; the plugin's `sync` handler does not clear `serverError` either. Fix: send the recovery, clear the error on `sync`. | `src/serve.luau`, `plugin/init.server.luau` | Lune | B (server), plugin task (banner) | |
| 11 | Med | Apply errors vanish after the next clean ack (`inSync` goes back to true though the failed change is never retried). Fix: keep errors until a full `sync`, or resync the client after errors. | `src/serve.luau` | Lune | B | |
| 12 | Med | Resets on services always fail ("no default"): `Lighting.Brightness` or the last `ReplicatedStorage` attribute keep their old values. Fix: handle Attributes and Tags before the `Instance.new` check; get service defaults another way. | `plugin/Apply.luau` | Studio | plugin task | |
| 13 | Med | `test --open` without PROJECT never locates the project, ignores `servePort` and `UMBILICAL_PORT`, and uses 34873. Fix: locate the project and share the CLI's port resolution. | `src/main.luau`, `src/test.luau` | code | A | fixed (A) (`tests/unit.luau`: test --open without PROJECT) |
| 14 | Med | `test` in auto mode can test another project served on the same port. Fix: compare `status.projectFile` with the requested project, else run hidden. | `src/test.luau` | code | A | fixed (A) (`tests/unit.luau`: test auto projectFile check) |
| 15 | Med | Non-UTF-8 output hangs `eval` (timeout) and stalls `/logs` forever (the unsendable batch is retried at the head of the queue). Fix: sanitize strings before encoding, answer with an error, drop bad log entries. | `plugin/init.server.luau`, `plugin/Logs.luau` | Studio | plugin task | |
| 16 | Med | A UTF-8 BOM in a CSV makes a language named `"﻿Key"` and entries without `key` (Rojo strips it). | `src/lib/middleware/csv.luau` | Lune | A | fixed (A) (`tests/parity.luau`: fixture-data `bom.csv`) |
| 17 | Med | YAML differs from Rojo: `- - 1` and multi-line plain scalars fail with "multiple documents"; `a: !!str 5` becomes `"!!str 5"`. | `src/lib/middleware/yaml.luau` | Lune | A | fixed (A) (`tests/parity.luau`: fixture-data `compact_seq.yaml`, `multiline_root.yaml`, `yaml_extra.yaml`; `tests/unit.luau`: yaml-*) |
| 18 | Med | `Axes` values cannot sync ("unknown value type Axes"); `Faces` and `Ray` have no plugin decoder either. | `plugin/Wire.luau`, `src/lib/wire.luau`, `docs/protocol.md` | Studio | plugin task | |
| 19 | Med | UNC paths are corrupted: `\\server\share\proj` normalizes to `/server/share/proj` (network shares, `\\wsl.localhost`). | `src/lib/path.luau` | Lune | A | fixed (A) (`tests/unit.luau`: normalize unc / join unc / parent unc) |
| 20 | Med | Patches can interleave while `UpdateSourceAsync` yields inside the message handler (unknown ids, acks out of order). Fix: one queue and one thread for `sync` and `patch`. | `plugin/init.server.luau`, `plugin/Apply.luau` | code | plugin task | |
| 21 | Low | A BOM in `.toml` fails the build; Rojo accepts it. | `src/lib/middleware/toml.luau` | Lune | A | fixed (A) (`tests/parity.luau`: fixture-data `bom.toml`) |
| 22 | Low | Project warnings go to stdout: `sourcemap` without `-o` prints a warning before the JSON, and `mcp` would corrupt JSON-RPC. | `src/lib/snapshot.luau` | Lune | A | fixed (A) (`tests/unit.luau`: sourcemap/mcp stdout pure JSON) |
| 23 | Low | A mistyped PROJECT silently falls back to the default port (`umbilical stop typo.project.json` can stop another server). | `src/cli.luau` | code | A | fixed (A) (`tests/unit.luau`: stop/status missing/broken PROJECT) |
| 24 | Low | An unreadable `ClientAppSettings.json` is overwritten with Umbilical's flags only, losing the user's. | `src/lib/studio_runner.luau` | code | A | fixed (A) (`tests/unit.luau`: corrupt ClientAppSettings.json) |
| 25 | Low | The wide plugin layout can lose its divider (`paneDivider` is hidden by the short layout and never shown again). | `plugin/UI.luau` | code | plugin task | |

Checked with no defect: blank and CRLF lines in MCP input, non-ASCII and 352-character paths, a second server on the
same port, `Init.luau` casing, BOM in YAML, large and negative-zero JSON numbers (same bytes as Rojo), `scripts/`.
