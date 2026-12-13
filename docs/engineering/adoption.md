# Umbilical after 0.6

Proposed 90-day plan · 13 December 2026 · Maintainer [Arthur S. Santos](https://github.com/arthurffht)

**The first demo should start with a broken Roblox game and end with a passing playtest.**
A creator opens an existing project, sees the failing line in their editor, accepts a fix and reruns
the same test. An agent can follow the same steps from a clean checkout. A reviewer can replay them.
Keep this path free, local and independent of any AI subscription.

This plan orders the work in the [technical roadmap](roadmap.md). Time boxes assume one maintainer.
Each exit test controls the next release. Cut scope if a test fails. All new commands below are proposals.
Ship the first useful slice before attempting the full cloud workflow.

## Starting point

- At ec23da9 the README has 389 lines, the agent guide has 126 and the Studio UI has 1,752.
  The working README with the new offline lookup has 406 lines. The panel's normal state exposes
  connection settings, counts, timestamps, three tabs and repeated successful sync messages.
- The plugin remembers ports. Each new published-place session needs another Enable sync.
  Edit sync writes local files over Studio edits. Starting Play is a different operation.
- Local builds, sourcemaps, sync and tests already work without a Rojo installation for end users.
  Keep Rojo as a development oracle. The local locate prototype returned 131 bytes for
  ServerScriptService.Server versus 2,894 bytes for the full fixture map with non-scripts.
  This measures one response size. It says nothing about latency or real-world adoption.
- Record fresh baselines before changing the UI. Keep a dated table of attempts, failures and sample sizes.
  Mark missing data as unknown. Never count fixture runs, CI downloads or forks as active users.

## Delivery order

| Window | Deliverable and implementation boundary | Exit test |
| --- | --- | --- |
| Days 1–7 | Ship a short README, tiny playable example with a deliberately failing test, English and Brazilian Portuguese quickstarts, contribution and security guides. Finish CLI and MCP locate. | On a clean Windows account, follow only the guide. Install, find the bug, fix it, run the test and uninstall. Repeat in CI for the offline steps. |
| Days 8–21 | Simplify the plugin and add a preview of the first sync. Implement explicit pairing for a development place in the plugin, protocol and server. | Pass the trust cases below in a disposable published place. At least 4 of 5 first-time testers reach a verified sync in 5 minutes from the download page. Record installation and restart time. |
| Days 22–35 | Link runtime frames to files, add a read-only MCP profile and make Play Solo runs reproducible. | Replay three public tasks on two MCP clients. Report first-attempt success, elapsed time, tool calls and response bytes. No unsolicited writes. |
| Days 36–50 | Measure large-project costs. Reuse the serve snapshot when its project and revision match. Keep a disk fallback. | Reproduce results on small and large fixtures. No stale answers after branch switches, deletes, renames or daemon restart. |
| Days 51–70 | Pilot Open Cloud testing on a private staging place with one explicit version. | Reproduce a pass, a failed assertion, denied permission, timeout and stale version. Confirm that the production place never changed. |
| Days 71–90 | Invite maintainers to repeat the workflow, fix the top three observed blockers and publish a tagged release after review. | Publish the reproduction steps, limitations and pilot results with consent. Seek three independent projects and two repeat users after 14 days. Report actual numbers, including misses. |

## GitHub and first run

Use a single light/dark hero showing the **actual** current plugin and one failing line turning green.
Lead with “Sync files, find Roblox errors and rerun playtests from your editor.” Keep release, CI
and license badges. Make the next action obvious on a phone. Target 80–110 lines with this order:

1. One-sentence promise, a captioned 30–45 second demo and a text equivalent.
2. “Try the sample” with copyable commands verified against the latest release. Offer a binary download
   alongside Rokit. Show the Studio restart and the first success message. Explain how to stop and undo.
3. “Bring a Rojo project” with a clean Git checkpoint, a dry run, how to stop the previous sync service,
   known differences and rollback. No project conversion or global removal of tools.
4. “Connect an agent” with one tested Codex example, a generic stdio config and links for other clients.
5. Platform status, evidence, community, license, maintainer and a link to the full docs.
   Keep experimental labels visible. Only advertise released features in the default quickstart.

Proposed tree, with one source of truth per topic:

```text
README.md                     entry point
CONTRIBUTING.md               first patch, review, tests, attribution
SECURITY.md                   private reporting and supported releases
AGENTS.md                     short working rules, links to engineering notes
examples/first-fix/           small original game, failing spec, expected result
docs/start/                   install, migrate, uninstall, pt-BR
docs/guides/                  Studio, Play, cloud, agents, troubleshooting
docs/reference/               CLI, JSON schemas, MCP, protocol, permissions
docs/evidence/                compatibility matrix, raw benchmarks, pilot reports
docs/engineering/             decisions, platform quirks and phase history
```

Move historical material with its links, leaving redirects for public paths. Keep required tool
configs at the root. Separate provider-specific instructions from the contributor guide. Keep the
existing issue forms, CI, release and soak workflows. Add link checks, clean-install smoke tests,
and a check that examples use flags in the tagged binary. Add a first-issue label with expected
behavior, files and a test. Offer one documentation, one fixture and one UI task. Credit every
human contributor. Do not require paid AI, Studio or cloud credentials for an offline contribution.

## Visual system and interaction

Keep the cable icon. Use one warm orange connector in the GitHub art, a neutral background and
a single action color. Render Studio surfaces from live theme tokens. The values below are design
references. Check contrast on the rendered states before shipping.

| Role | Dark | Light |
| --- | --- | --- |
| Canvas / panel | #10151D / #19212D | #F5F7FA / #FFFFFF |
| Primary / secondary text | #F4F7FB / #B5C1D1 | #152233 / #46576D |
| Brand mark | #FF9048 | #AF4700 |
| Primary action with white text | #215BCC | #174DB8 |
| Synced / attention / failed | #53D9AE / #FFCB70 / #FF929F | #086449 / #805200 / #AB2039 |

Use Studio's own typeface, monospace only for paths and commands, 4/8/12/16 px spacing,
clear focus rings, text labels with icons, and no animation required to understand state.
Target 4.5:1 for normal text. Test both themes at 240, 320 and 480 px, increased text size,
long translated labels and keyboard navigation. Preserve the existing compact strip.

| State | Visible content | Primary action |
| --- | --- | --- |
| Disconnected | Project and one actionable reason | Copy serve command |
| New published target | Project → place, environment, changes and overwrite warning | Review changes |
| Synced | Project, environment and last acknowledged revision | Run test |
| Play running | Test name, duration, queued file changes | Stop test |
| Paused | Pending count and target | Review and resume |
| Error | First actionable file and line with short cause | Open file |
| Conflict | Both origins and affected paths | Compare |

Move port, timestamps, revision history, successful logs and diagnostic export under Details.
Keep Pause, disconnect and forget-device actions reachable without opening logs. Never merge
sync status with test results. A synced project can have a failing test.

## Remove repeated clicks safely

1. Keep local behavior. For a published place, establish a read-only handshake before sending any patch
   or allowing evaluation. Validate the universe, place, project and configured allow/block lists.
2. Preview adds, edits and deletes with paths. Offer “Once”, “Remember on this device” and “Cancel”.
   Default to Once. Store opt-in locally, never as an attribute in a shared place. Bind it to the
   exact project checkout, universe, place, environment and a paired server identity. A port or a
   project-supplied name alone cannot establish trust. Prototype the pairing mechanism first.
3. Resume a paired development session only after validating the binding and detecting no divergence.
   Pause on changed Studio content, new destructive operations, changed identity, blocked place,
   missing baseline, Team Create conflicts or a new place. If identity or drift cannot be checked,
   fall back to a fresh preview. Keep production approval per session. Provide Forget and Disconnect.
4. During Play, keep changes pending until Edit resumes. Recheck the target, show conflicts and
   acknowledge the revision before rerunning tests. Never treat opening a place as consent to publish.

Test reopening a paired dev place three times with zero extra clicks, another checkout on the same
port, a changed PlaceId, a modified script in Studio, deletion, revoked pairing, restart during Play,
two Studio windows, interrupted sync and recovery. Require zero writes in every denied case.

## The agent workflow

- Start read-only. Expose capabilities, project identity, status, locate, diagnostics, logs with a cursor
  and a bounded tree. Keep evaluation, tests that execute code and cloud writes separately opt-in.
  Treat log text as untrusted data. Redact secrets and absolute home paths from shared reports.
- Map a stack frame to a project-relative path, line, test, realm, revision and evidence. Preserve the
  original frame. Return all candidates for duplicate names and an explicit unresolved result for
  runtime clones. Never guess which file to edit. Add an editor link through the native helper.
- Proposed CLI path: `umbilical check --json`, `umbilical test --open --json`,
  `umbilical test --hidden --json` and `umbilical test --cloud --env staging --json`.
  Reuse current flags where available. Version the report, provide stable error codes and document
  timeouts, cancellation and nonzero exits. Keep CLI and MCP behavior in the same fixtures.
- Test the same broken module, failing playtest and multi-file rename with a clean checkout and
  a fixed prompt. Run five repetitions per client per task with and without project tools.
  Record client, model, project SHA, permissions and failures. Verify the patch with independent
  assertions. Publish results even if the baseline wins. Do not send private code to hosted models.

## Cloud and performance

Keep Studio Play Solo for client input and rendering. Use [Open Cloud Luau execution](https://create.roblox.com/docs/cloud/reference/features/luau-execution)
for headless assertions against a specific staging version. Report the version and source digest.
If local edits differ, explain the mismatch. Never silently upload them. Separate build, staging
upload, test and production release. Show the target, diff and digest before a write. Use scoped
credentials via OS secret stores or CI secrets. Keep credentials out of tracked files and MCP.
Handle rate limits, bounded retries, cancellation, log redaction and duplicate submissions.
Postpone production automation until staging recovery and version rollback have been rehearsed.

Use the existing Zig and Swift helpers. Benchmark cold startup, idle CPU, peak RSS, warm lookup,
save-to-acknowledgement p50/p95, full resync and reconnect on 100, 1,000 and 10,000 scripts.
Record hardware, runner, tool versions, cache state and 30 samples per scenario. Pin a baseline.
Investigate repeatable p95 regressions above 10% before release. Keep byte parity and run the strict
corpus before tagging. Separate native hardware, emulation, CI-only builds and real Studio support.
Prioritize real Mac and Windows Arm testers. Keep Linux focused on builds, agents and cloud tests.

## Evidence for maintainers

The [program guidance](https://developers.openai.com/codex/community/codex-for-oss/) invites
applications from projects with an important ecosystem role. These are internal milestones only.
The [application](https://openai.com/form/codex-for-oss/) asks for a public repository and profile
and the maintainer's role. Make the evidence easy to find from the repository itself.

- Week 1: verify profile and release links, identify Arthur as maintainer and document review,
  support and release responsibilities. Link one real fix to its regression test and release.
- Week 3: publish a reproducible example and a migration guide. Invite feedback through opt-in
  channels only after approval. Ask where setup stalled, whether the user returned and why.
- Week 5: review readiness. Apply when the demo, release and maintenance evidence are public and
  accurate. Do not wait for a star target. Add independent reports as they arrive, with consent.
- Monthly: track completed first runs, repeat projects, externally reported issues resolved and
  median time to first response. Keep anonymous aggregate counts separate from named case studies.
  Use voluntary reports, no background telemetry. Describe how Codex helps reproduce issues,
  inspect native changes, create tests and review releases under human supervision.

Defer a website, a general package manager, automatic two-way writes, asset management and a full
runtime rewrite until pilot evidence identifies a blocker. Revisit priorities after each pilot.
