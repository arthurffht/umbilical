# MCP reference

`umbilical mcp` serves seven tools over stdio using newline-delimited JSON-RPC
2.0. Start it from the project folder or pass the project as an argument.
See [client setup](../guides/agents.md#set-up-your-mcp-client) for examples.

Tool parameters are optional unless specified below. For tools that accept
`port`, the parameter overrides the port chosen at launch. The launch
defaults are `--port`, `UMBILICAL_PORT`, the project's `servePort` and
34873, in that order.

## umbilical_locate

Map an instance to its source files or a file to its instances. The tool
reads the project on disk and works without Studio or `serve`.
Supply exactly one of `instance` and `file`.

| Parameter | Type | Meaning |
|---|---|---|
| `instance` | string | Exact dotted path below the project root, such as `ReplicatedStorage.Shared.Config`. |
| `file` | string | Path relative to the project folder. |

## umbilical_status

Report the project, revision, instance count, connected Studios, `inSync`
state, apply errors, warnings, `rebuildNeeded` properties and log buffer
statistics.

| Parameter | Type | Meaning |
|---|---|---|
| `port` | integer | Override the live server port. |
| `waitForSync` | boolean | Wait for Studio to acknowledge the latest revision. |
| `timeoutSeconds` | number | Wait timeout in seconds. Defaults to 15. |

## umbilical_tree

Walk the live DataModel in the connected Studio. A shallow query with
`depth: 0` inspects a single instance.

| Parameter | Type | Meaning |
|---|---|---|
| `path` | string | Instance path such as `Workspace` or `ReplicatedStorage.Shared`. Defaults to `game`. |
| `depth` | integer | Maximum recursion depth, from 0 to 10. Defaults to 3. |
| `maxNodes` | integer | Maximum nodes to return, from 1 to 1000. Defaults to 200. |
| `includeProperties` | boolean | Include attributes, tags, common properties and script `Source` previews. |
| `clientId` | integer | Target a specific connected Studio client. |
| `port` | integer | Override the live server port. |

## umbilical_logs

Read Studio Output streamed from `LogService.MessageOut`. Use the sequence
number from the last read as the cursor for the next read.

| Parameter | Type | Meaning |
|---|---|---|
| `since` | integer | Return entries whose sequence number is greater than this value. |
| `level` | string | Comma-separated filter for `output`, `info`, `warning` and `error`. |
| `contains` | string | Case-insensitive substring filter on the message. |
| `limit` | integer | Maximum log entries. Defaults to 200, with a cap of 2000. |
| `clear` | boolean | Clear the server log buffer after reading. |
| `clientId` | integer | Filter logs to one Studio client. |
| `port` | integer | Override the live server port. |

## umbilical_eval

Execute Luau in Edit mode with the plugin's DataModel access. Returns
captured `print` and `warn` output and the serialized return value.

| Parameter | Type | Meaning |
|---|---|---|
| `code` | string | Luau source code. Required. |
| `timeoutSeconds` | number | Execution timeout in seconds. Defaults to 30, with a cap of 600. |
| `clientId` | integer | Target a specific connected Studio client. |
| `port` | integer | Override the live server port. |

## umbilical_playtest

Run Play Solo in the connected Studio via
`StudioTestService:ExecutePlayModeAsync(args)`. Returns the value passed to
`StudioTestService:EndTest(result)` and logs emitted during the run.

| Parameter | Type | Meaning |
|---|---|---|
| `args` | JSON value | Passed to `ExecutePlayModeAsync` and available from `GetTestArgs()`. |
| `timeoutSeconds` | number | Playtest timeout in seconds. Defaults to 180, with a cap of 600. |
| `retries` | integer | Retries when Studio returns nil immediately while settling. Defaults to 3. |
| `clientId` | integer | Target a specific connected Studio client. |
| `port` | integer | Override the live server port. |

## umbilical_test

Run Edit-mode scripts and Play Solo tests in sequence and return a test
report. With no explicit jobs, the runner discovers `.spec` modules. See
the [testing guide](../guides/testing.md).

| Parameter | Type | Meaning |
|---|---|---|
| `project` | string | Path to a `*.project.json` file or project folder. Defaults to the project selected at launch or the current folder. |
| `mode` | string | `open` uses connected Studio. `hidden` launches fresh Studio. `auto` (default) uses connected Studio when available and otherwise launches hidden Studio. |
| `scriptPath` | string | Edit-mode test file path, relative to the MCP process's working directory or absolute. |
| `code` | string | Inline Edit-mode test code. |
| `playtests` | array | List of argument values passed in order to `StudioTestService:ExecutePlayModeAsync`. |
| `timeoutSeconds` | number | Timeout per step in seconds. Defaults to 150. |
| `port` | integer | Override the live server port. |
