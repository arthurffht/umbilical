# Run Studio tests

`umbilical test` runs Edit-mode specs and Play Solo tests through
`StudioTestService`. It can use the open Studio connected to `umbilical serve`
or launch a fresh Studio through the official RunScript CLI.

## Use the Studio you have open

Start [live sync](studio.md#start-and-stop-a-sync-session) and run
`umbilical test --open` from your project folder. The runner waits for Studio
to acknowledge the latest revision before starting the tests.

With no jobs specified, the runner discovers ModuleScripts whose names end in
`.spec` in `ReplicatedStorage`, `ServerStorage` and `ServerScriptService`.
Each module can return a result or a function that produces one. An error or
`false` fails the spec. A result table can provide `passed`, `failed` and
`failures`. The runner also reports when it finds no spec modules.

To provide specific jobs, repeat `--script FILE` for Edit-mode Luau files,
`--eval CODE` for inline Luau or `--playtest JSON` for Play Solo.
Edit-mode jobs run before the playtests. Replace `tests/run.luau` in the
examples with your test script.

```bash
umbilical test --open --script tests/run.luau --playtest '{"bench":"DriveBench"}'
```

In Play Solo, use `StudioTestService:GetTestArgs()` to read the arguments
passed to `ExecutePlayModeAsync` and `StudioTestService:EndTest(result)`
to send back a result.

## Launch a hidden Studio

```bash
umbilical test default.project.json --hidden --script tests/run.luau --json
```

`--hidden` launches a fresh Studio on Windows or macOS. Umbilical sets
`StudioDelayRenderThrottleOnFocusLoss` in Studio's `ClientAppSettings.json`
so a hidden session can run at full speed. It hides the windows of that
Studio and returns keyboard focus to your previous window. Use `--show`
to see the launched window while debugging.

With neither `--open` nor `--hidden`, the runner uses a connected Studio
serving the project when available and otherwise launches a hidden one.
On Linux, use `--open` with a [connected Studio](../start/install.md#linux).
See the [CLI reference](../reference/cli.md#test) for timeouts and JSON output.
