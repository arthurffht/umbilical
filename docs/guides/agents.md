# Connect an agent

`umbilical mcp` exposes Studio to clients using the
[Model Context Protocol](https://modelcontextprotocol.io). Agents can wait
for sync, inspect the live DataModel and Studio Output, run Luau in Edit
mode and run tests.

## Set up your MCP client

Start `umbilical serve` for the project and connect Studio for live tools.
Make `umbilical` available on the client's `PATH` or use its full executable
path in the command. For a generic stdio configuration, see
[Connect an agent](../../README.md#connect-an-agent) in the README.

If the client runs from another directory, pass the project folder or
`*.project.json` after `mcp` in `args` so offline lookups use the right
project. If you run `serve` on a custom port, pass `"--port", "34900"` in
`args` or set `UMBILICAL_PORT` to that server's port. The default is 34873.

### Claude Code

```bash
claude mcp add umbilical -- umbilical mcp
```

### Codex

```bash
codex mcp add umbilical -- umbilical mcp
```

### Cursor

Put this in `.cursor/mcp.json`.

```json
{
  "mcpServers": {
    "umbilical": {
      "command": "umbilical",
      "args": ["mcp"]
    }
  }
}
```

### VS Code

Put this in `.vscode/mcp.json`.

```json
{
  "servers": {
    "umbilical": {
      "type": "stdio",
      "command": "umbilical",
      "args": ["mcp"]
    }
  }
}
```

## Find the source of a Studio error

Given a stack frame in `ServerScriptService.Server`, call `umbilical_locate`
with `{"instance":"ServerScriptService.Server"}`. To check what a change
affects, call it with `{"file":"src/server/init.server.luau"}`. Try both
directions from this checkout.

```bash
umbilical locate tests/fixtures/full --instance ServerScriptService.Server --json
umbilical locate tests/fixtures/full --file src/server/init.server.luau
```

Use the exact dotted instance path below the project root and the file path
relative to the project folder. Each query reads the current project from
disk without Studio or `serve`. The result includes all matches, even when
names collide. An instance declared inline can have no direct files. Runtime
clones and unsaved Studio changes are visible only in the live tree.

## Reproduce an error and check the fix

1. Call `umbilical_status` with `{"waitForSync":true}` and check for apply
   errors before inspecting or running tests.
2. Read Studio Output with `umbilical_logs`. Filter by level or message, and
   keep the sequence cursor for the next read. Use `umbilical_tree` for the
   live path and `umbilical_locate` to find the corresponding files.
3. Save the fix, wait for sync again and run `umbilical_test` or
   `umbilical_playtest`. Use `umbilical_eval` to inspect values in Edit mode.

See the [MCP reference](../reference/mcp.md) for all seven tools and their
parameters, and the [sample](../../examples/first-fix/README.md) for a
complete walkthrough.
