# First fix: Lantern Run

Lantern Run is a tiny example game about collecting coins by lantern light. Coins collected in a row form a
streak: every full 3 of them adds 1 bonus point.

It ships with a bug on purpose, and a test that catches it. Your job is to see the test fail in Roblox Studio, fix
the code on disk and see it pass.

| File | What it is |
| --- | --- |
| `default.project.json` | Where each folder goes in the game (Rojo's project format) |
| `src/shared/Score.luau` | The scoring rules |
| `src/shared/Score.spec.luau` | Their test |
| `src/server/init.server.luau` | A server script that scores a sample round |

## Before you start

Install Umbilical and its Studio plugin (`umbilical plugin install`), then open a new Baseplate in Roblox Studio.

## Walkthrough

```
cd examples/first-fix
umbilical locate . --instance ReplicatedStorage.Shared.Score
umbilical serve
umbilical test --open
```

1. `locate` shows which file holds the `Score` module, without Studio.
2. `serve` syncs the project into the open Baseplate. A new Baseplate is a local place, so it syncs with no click.
   It keeps running, so run the next command in a second terminal, in the same folder.
3. `test --open` runs the test in that Studio. It fails and lists each expectation that broke, such as
   `streakBonus(3): expected 1, got 0`. The same lines appear as warnings in Studio's Output window and in
   `umbilical logs --level warning`.
4. Open `src/shared/Score.luau`, fix the line and save. `serve` sends the change to Studio.
5. Run `umbilical test --open` again. It passes.

## Without a window

`umbilical test --hidden` runs the same test in a fresh hidden Studio, built from the files: no `serve` and no open
place needed (Windows and macOS). Add `--json` for a machine-readable report.

## Stopping

Press Ctrl+C in the terminal that runs `umbilical serve`.
