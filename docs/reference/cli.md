# CLI reference

`PROJECT` is a `*.project.json` file or a folder with `default.project.json`.
Commands normally look for a project in the current folder when `PROJECT` is
omitted. You can pass a long option's value as `--option value` or
`--option=value`.

## build

```text
umbilical build [PROJECT] (-o <FILE> | --output <FILE> | --plugin <NAME>) [--watch [--notify] [--no-tray]]
```

Build a place (`.rbxl`, `.rbxlx`) or a model (`.rbxm`, `.rbxmx`).
Use `-o` or `--output` for an output path, or `--plugin` to write a model
with the given name in Studio's local Plugins folder. The plugin name must end
in `.rbxm` or `.rbxmx`. `--watch` rebuilds after relevant changes. Press
Ctrl+C to stop. With `--watch`, `--notify` and `--no-tray` control the
[status icon and notifications](../guides/studio.md#watch-builds-and-sourcemaps).

## locate

```text
umbilical locate [PROJECT] (--instance <PATH> | --file <PATH>) [--json]
```

Find source files by dotted instance path below the project root, or find
instances by project-relative file path. Supply exactly one of `--instance`
and `--file`. `--json` prints the structured result. This command reads the
project from disk and works without Studio or `serve`.

## sourcemap

```text
umbilical sourcemap [PROJECT] [-o <FILE> | --output <FILE>] [--include-non-scripts] [--absolute] [--watch [--notify] [--no-tray]]
```

Write a sourcemap for luau-lsp to stdout or a file. `--include-non-scripts`
also keeps instances that are neither scripts nor contain scripts.
`--absolute` uses absolute file paths. `--watch` requires `-o` or
`--output` and rewrites the output when it changes. Press Ctrl+C to
stop. `--notify` and `--no-tray` require `--watch`.

## serve

```text
umbilical serve [PROJECT] [--port <PORT>] [--sourcemap <FILE> | --no-sourcemap] [--notify] [--no-tray]
```

Watch the project and sync it into Roblox Studio through the plugin. The
server binds to `127.0.0.1` using `--port`, the project's `servePort` or
34873, in that order. It serves model projects under `ServerStorage`.

By default, `serve` keeps `<project>/sourcemap.json` current in
`--include-non-scripts` format. Override the output path with
`--sourcemap <FILE>` or turn it off with `--no-sourcemap`.
`--notify` reports when the project breaks and when it builds again.
`--no-tray` or `UMBILICAL_NO_TRAY=1` disables the status icon.

## status

```text
umbilical status [PROJECT] [--wait] [--port <PORT>] [--timeout <SECONDS>] [--json]
```

Show the project, revision, Studio clients and any sync errors. `--wait`
waits for Studio to acknowledge the latest revision. The wait timeout
defaults to 15 seconds. `--json` prints structured output.

## logs

```text
umbilical logs [PROJECT] [-f | --follow] [--port <PORT>] [--level <LEVELS>] [--contains <TEXT>] [--since <SEQ>] [--limit <N>] [--clear] [--json]
```

Read buffered Studio Output or follow it continuously with `-f` or
`--follow`. `--level` accepts a comma-separated list of `output`, `info`,
`warning` and `error`. `--contains` matches a case-insensitive substring.
`--since` keeps entries after a sequence number. `--limit` caps the returned
entries (default 200). `--clear` clears the server buffer after reading.
`--json` prints JSON, or one JSON object per log entry with `--follow`.

## eval

```text
umbilical eval <CODE> [--port <PORT>] [--timeout <SECONDS>] [--json]
```

Run Luau in Edit mode in the connected Studio. The execution timeout defaults
to 30 seconds. Use `--json` to get the response with captured output and
serialized return values.

## test

```text
umbilical test [PROJECT] [--open | --hidden] [--show] [--script <FILE>] [--eval <CODE>] [--playtest <JSON>] [--timeout <SECONDS>] [--port <PORT>] [--json]
```

`--open` uses the open Studio connected to `serve`. `--hidden` launches a
fresh Studio. `--show` keeps the launched window visible for debugging.
By default, the runner uses the open Studio when available for the project
and otherwise launches a hidden one.

Repeat `--script` and `--eval` to run several Edit-mode jobs. Repeat
`--playtest` to pass JSON arguments to each Play Solo job. With no jobs
specified, the runner discovers `.spec` modules. `--timeout` sets the
per-step timeout (default 150 seconds). `--port` selects the live server
for open mode. `--json` prints the full report to stdout. See
[Run Studio tests](../guides/testing.md) for examples.

## mcp

```text
umbilical mcp [PROJECT] [--port <PORT>]
```

Serve MCP over stdio. `PROJECT` sets the project for offline lookups and
test runs. See the [MCP reference](mcp.md).

## stop

```text
umbilical stop [PROJECT] [--port <PORT>]
```

Gracefully shut down a running `umbilical serve`.

## doctor

```text
umbilical doctor [PROJECT] [--port <PORT>] [--json]
```

Report the status of Studio, the plugin and icons, hidden-test settings,
the watcher, the project and the live server. `--json` prints structured
diagnostics. See [Diagnose your setup](../start/install.md#diagnose-your-setup).

## plugin install

```text
umbilical plugin install
```

Install the Umbilical Studio plugin and its toolbar icons. Restart Studio to
load the plugin.

## help and version

```text
umbilical help
umbilical --help
umbilical -h
umbilical version
umbilical --version
umbilical -V
```

Show command usage or print the version.

## Client ports

Commands that connect to `serve` default to `--port`, then
`UMBILICAL_PORT`, then `servePort` in the resolved project, then 34873.
For `serve` itself, use `--port` or set `servePort` in the project file.

## HTTP API

`serve` also exposes an API at `http://127.0.0.1:<port>`. See the
[protocol specification](../protocol.md#http-api-for-agents-and-cli) for
request and response formats.

- `GET /status` (also `GET /`)
- `POST /sync/wait`
- `GET /logs`
- `POST /logs/clear`
- `POST /tree`
- `POST /eval`
- `POST /playtest`
- `POST /stop`
