# Executable integration contracts

`make test-integration` builds the CLI, a test-only clock launcher and a Zig runner. `make test` includes it.
Neither target needs the sibling Go checkout. `make test-differential` runs the
same scenarios against `~/.local/bin/jeeves-go`. For another reference, use
`zig build test-integration -Doracle=/absolute/path/to/jeeves-go`.
Go `df124e7b056172dce13801fb711a9dd1fabd0fde` predates the current per-role defaults and thinking selection, inactivity trigger, `stop`, and pane-gone startup shortcut.
The last two differences affect `stop-manager`, `rex-closed-launch`, and `deputy-main-only`.
Full differential success needs the `jeeves-go-sync` update.
The standalone suite runs 63 scenarios.
The ready-boundary protocol in `jeevesroot-pwfw.51` supersedes the old Go manager prompt bytes.
The four agent-selection pins and `rex-uncertain-launch` pin are now historical comments in `integration-pinned-go-evidence.tsv`.
Their executable assertions remain active. New prompt checks cover helper failures, worker inspection, the ready reply, and event-driven follow-up.
Both main and deputy launches must receive the protocol. Deputies leave inbox triage to the main manager.
These checks prove delivered instructions, not live agent compliance. A differential oracle must include this protocol change.

The runner imports only the Zig standard library. Each scenario owns separate
homes, state, logs, tool directories, and repository trees for each executable.
All scratch files and evidence stay in `.agents/plans/pwfw37-integration-tests/`.
Each run uses a separate PID-named directory under `runs/`.
`last-run.txt` names the latest directory. Raw captures remain under each retained fixture's `capture/` directory.
A scenario never uses a real home, terminal server, model, broker, or network.
PATH contains only the test's fake tools. The Zig runner also acts as those tools
through fixture-owned symlinks. It records each invocation and rejects inherited
agent identities. Unsupported fake behavior must fail rather than call a host tool.

Each command has a 12-second whole-process deadline. Output goes to private files,
so pipe backpressure cannot deadlock the runner. The runner waits for the direct child and checks that `waitpid` reports no unreaped child.
It checks that every recorded fake PID is absent.
It kills its private process group on every exit path.
Success removes temporary fixture trees but retains output/effect evidence.
Failures retain the fixture for inspection.

Differential comparison includes stdout, stderr, exit status, file contents,
file types, link targets, and permissions under home/state/logs/output.
It also compares sorted mutating fake-tool requests with duplicate requests retained.
Read-only probe counts are not a public contract. Their full logs remain in retained fixtures.
Normalization replaces fixture roots, RFC3339 times, numeric `pid` fields,
and numeric `checked_at`/`started_at`/`quiet_since` fields.
Raw results still supply every exit, phase, boundary, cursor, and quiet-start assertion.
Only `state/session-learning/activity.json` replaces its 64-character lowercase hexadecimal `fingerprint` with `<ACTIVITY_FINGERPRINT>`.
That hash includes fixture paths and filesystem metadata. All other fingerprints remain unchanged.
The `skill show instance-guide` comparison replaces one exact sentence:
`The binary contains the neutral worker prompt and the Zig extractor.`
The same sentence with `Go` receives the same `<IMPLEMENTATION>` placeholder in place of the language name.
No other guide text changes. Raw captures retain the original sentence and values.
The init case checks its path-derived identity before normalization replaces that exact identity.
The executable's absolute path becomes `<BINARY>`.
The coordinator approved one additional normalization for watchdog run IDs.
Each side first checks the exact Go format: twelve lowercase hexadecimal digits.
It also checks that stdout, receipt, session argument, and prompt contain the same ID.
Only then does normalization replace that run's ID.
The agent-selection, idle-trigger, watchdog-output, and coordinator-output scenarios also check session-learning IDs as 32 lowercase hexadecimal digits.
The watchdog-output scenario checks both generated watchdog IDs and their session identities before replacement.
Each launch is selected by its label and exact session ID, so successive launches cannot reuse the wrong recorded arguments.
For Claude workers, both executables must derive the same UUID from their own run ID.
The test independently applies SHA256 and the UUID version-4 and variant bits from Go's contract.
Before replacement, stdout, launch argv, embedded prompts, and persisted run records must agree.
Learning descriptions and all four ledger comments must carry that same run ID, session ID, and agent name.
Normalization replaces only these checked IDs, including their occurrences in output directory names.
It also handles numeric `pid` fields inside JSON-encoded ledger comments.
The learning title must equal `session-learning ` plus the date from that run's `until` value.
Only that full title becomes `session-learning <RUN_DATE>`.
No other random values or date-only values are normalized.
Object keys, array order, whitespace, diagnostics, other fingerprints, and exit codes remain unchanged. The CLI version is not compared because the
Zig experiment and Go reference intentionally have different release identities.

## Normalization validation for pwfw.55

The help regression failed before the fix and passed after `--drop` joined the top-level intake usage.
`make format`, `make check`, and `make test` passed with all 53 integration scenarios.
A comparison against a second execution of the current Zig clock launcher passed all 53 scenarios across separate fixture directories.
Before normalization, that comparison reported differences for idle-trigger, watchdog-output, and coordinator-output.
A local reference wrapper changed only the guide's extractor name from Zig to Go. `skills-and-prompt` passed.
Changing `neutral worker prompt` to `CHANGED worker prompt` instead produced a comparison failure.
These wrapper observations cover guide comparison only. They do not prove Go behavior.

`make test-differential` against installed `jeeves-go` version `0.3.79` failed as expected.
It reported 32 passing scenarios, 11 reference assertion failures, and 10 evidence differences.
The reference lacks the current agent selection, ready-boundary instructions, two-hour inactivity admission, coordinator exclusions, and intake `--drop`.
It still requires `interval_days`, so all four learning admission/output scenarios stop before their new behavior runs.
The remaining differences expose older worker identity cleanup, bridge assets, watchdog receipts/session history, guides, intake diagnostics, and agent details in doctor output.
No assertion or comparison was skipped to accommodate this older reference.

Logs remain under ignored `.agents/plans/pwfw55/`.
`differential-after.log` names retained evidence under `runs/65313` in the integration scratch directory.
`self-direct-after.log` records the 53-scenario comparison against the current Zig executable.
`self-after.log` records the extractor-name wrapper probe, and `guide-negative.log` records the rejected guide change.

## Coverage inventory

| Scenario | Public contract and credible regression |
| --- | --- |
| `cli-basics` | Home-free help. A malformed invocation returns 2 without stdout. |
| `tasks-empty` | Empty JSON buckets and human empty state. Tool environment isolation. |
| `events-cursors` | Partial lines retained, both streams drained once, truncation reset, private cursor mode. |

The existing Python suites remain the primary owners of their established process
contracts. The new suite adds independently isolated differential filesystem
proof, not private-helper replays. No production exports or test flags were added.
The following groups add 28 scenarios to the initial three.

| Scenarios | Contracts |
| --- | --- |
| `reports-roundtrip` | Stdin notes, decisions, index updates, unread filters, and invalid-path refusal without report edits. |
| `skills-and-prompt`, `skills-install-ownership` | Bundled guides, rendered brief, install links, repeat setup, and preservation of operator edits. |
| `remote-fail-closed` | SSH failure status and stderr, absolute-path validation, and no local filesystem fallback. |
| `intake-track-drive` | Track and drive filing, returned IDs, durable inbox events, and conflicting-mode refusal. |
| `intake-drop` | Drop filing through stdin, returned mode and ID, durable drop event, inbox label, and captured filesystem/tool effects. |
| `intercom-contract-missing` | Missing client-package refusal without listener or inbox creation. |
| `deputy-main-only` | Deputy callers cannot appoint, release, restart, stop, dispatch a watchdog, or start a manager. |
| `restart-handoff-refusal` | Missing or uncommitted handoff refusal, plus incomplete internal arguments. |
| `herdr-no-caller` | Missing caller-pane refusal without terminal ownership or manager receipt. |
| `watch-empty-heartbeat` | Two polls persist a valid heartbeat without spurious task events. |
| `maintenance-read-only` | Local-change JSON/table and housekeeping preserve the instance files. |
| `projects-watch-stable` | Stable reports produce no reply events or report edits. |
| `learning-policy-missing` | A missing policy prevents dispatch and leaves only the declared lock. |
| `init-home` | New-home files, path-derived identity, and existing-destination refusal. No login-service offer. |
| `doctor-read-only` | Tool diagnostics do not change runtime or home files. |
| `extract-normal` | Extraction writes a digest and matching inventory without source edits. |
| `audit-extract-*` | Separate accountnozzle, later `.key`, Bearer plus form feed, and U+00A0 probes from the audit. |
| `audit-beads-*` | Separate null, empty object, null issues, uppercase envelope, and uppercase issue fields. |
| `audit-credential-jwt-dash` | JWT token punctuation and fingerprint comparison. No token disclosure or instance edits. |
| `audit-duration-subnanoseconds` | Fractional nanosecond parsing for `.5ns.5ns`. No instance edits. |

Audit scenarios enforce process and storage invariants in the default suite.
The default suite requires pinned scenarios to match their Go evidence hashes.
Any mismatch fails, even without Go installed.
The optional comparison runs the Go executable and compares current evidence directly.

## Lifecycle coverage

These scenarios cover resource ownership, recovery and admission through the CLI.

| Scenarios | Contracts |
| --- | --- |
| `rex-manager-lifecycle` | Durable launch intent, one launch, live reuse, matching heartbeat, pinned server, and backend-conflict refusal. |
| `rex-ambiguity-and-remote` | Duplicate-session refusal and nonlocal-server refusal. |
| `rex-uncertain-launch` | Creation followed by transport failure leaves intent. Recovery reuses the manager without another launch. |
| `rex-closed-launch` | Missing panes permit immediate recovery. A moved pane or terminal read error does not. Unconfirmed intent gives separate guidance and can be cleared with `stop`. |
| `stop-manager` | A refused stop preserves the receipt, tab, and live process. Only the live PID receives SIGTERM. Zombies do not delay teardown. Lock errors keep their cause. Reused tabs stay open, and a failed close still reports completed teardown. |
| `new-interview-isolation` | A separate interview tab does not overwrite manager ownership. |
| `deputy-release-lifecycle` | Epic ownership, active-task reassignment, report routing, open-tab refusal, and release without reopening closed work. |
| `watchdog-idle` | No supervised work means no terminal launch. |
| `watchdog-dispatch-replacement` | Parked-work filtering, cross-file run-ID agreement, owned replacement, and refusal after receipt tampering. |
| `spring-populated-sections` | Populated sections and the combined report remain read-only and omit synthetic credential values. |
| `herdr-read-only-topology` | Explicit caller alias, exact manager topology, malformed response ID, and moved-pane refusal. |
| `intercom-bridge-wiring` | Embedded asset extraction, listen/list/send/ask/reply argv, stdin, duplicate-listener lock, and deputy context. |
| `learning-admission-guards` | Disabled, not-idle, and busy results, including an overdue quiet period with an open review. Policy drift fails before dispatch. Repeated failure produces one event and no cursor. |
| `init-missing-prerequisite` | A missing ledger tool refuses initialization before destination creation. |
| `extract-private-review` | Time-window boundaries, malformed records, redacted private digests, unchanged sources, and contended-lock refusal. |
| `remote-shell-quoting` | Fish and POSIX-shell requests preserve special characters in argv. Transport failure never creates a local filing. |

`tests/fake_rex.zig` models terminal resources without executing a payload.
It inspects the actual launch-intent receipt before it creates a manager, deputy, or watchdog tab.
`tests/fake_br.zig` models only the ownership queries and updates used in the lifecycle.
The fake ledger is a filesystem effect, so differential mode compares every transition.
`tests/fake_herdr.zig` returns schema-shaped read-only responses. It never contacts a socket.
The fake Node records bridge context and stdin. It does not impersonate a working broker.

All new fixtures use Zig. No new Python fixture is required.
The existing Python suites retain their PTY, cancellation, timeout, Git, and release-version contracts.
The build supplies their TMPDIR inside the same workspace scratch directory.

## Agent selection

Eleven agent-selection scenarios cover the launch contracts.
They use the same executable boundary and terminal fakes as the lifecycle scenarios.
They do not import production helpers or add test-only flags.

| Scenarios | Contracts |
| --- | --- |
| `agents-default-idle` | Omitted agent configuration selects Claude managers with `claude-opus-5-5` and Pi workers with `openai/gpt-6.2-sol`, both at `medium` thinking. Every launch passes `--effort medium` or `--thinking medium`. |
| `agents-models-idle` | Manager and worker model values remain one argument, including spaces and quotes. Configured thinking levels pass through the program's own flag. |
| `agents-claude-worker-idle` | Claude workers use correctly derived UUIDs and `--effort`. Launch argv, prompts, ledger records, and receipts agree. |
| `agents-claude-default-idle` | A worker program change to Claude Code without a model uses the Claude Code default, never the Pi model. |
| `agents-deputy-idle` | An `agents.deputy` override applies to the deputy tab only. The main manager keeps its own selection, and an omitted deputy selection falls back to the built-in manager defaults. |
| `agents-watchdog-idle` | An `agents.watchdog` override applies to the watchdog check only, while session learning keeps the worker selection. An omitted watchdog selection falls back to the built-in worker defaults, not the configured worker values. |
| `agents-empty-selection-idle` | Explicit empty models and thinking levels pass no argument and leave each agent's own default in charge. |
| `agents-unsupported` | Pi managers and unknown programs return Go's exact errors before any tool call or runtime change. |
| `agents-deputy-unsupported` | Pi or unknown deputy programs and unsupported deputy thinking values fail before terminal access. |
| `agents-watchdog-unsupported` | Unknown watchdog programs and unsupported watchdog thinking values fail before terminal access. |
| `agents-invalid-thinking` | Values outside the selected program's accepted list fail before terminal access, name the program, and list the accepted values. |

Each launch scenario exercises the main manager, a new interview, a deputy, a watchdog, and a session-learning review.
Managers and interviews use the manager selection. Deputies use the deputy selection. The watchdog check uses the watchdog selection. Learning launches use the worker selection.
Interviews do not acquire the manager system instructions.
Manager instructions and worker briefs include the selected worker launch command with its model and thinking arguments.
Doctor reports the selected programs, resolved executable paths, models and thinking levels for manager, deputy, worker and watchdog. It also reports whether each value is a built-in default or configuration.
Distinct configured paths make sure that launchers do not confuse protocol names with executable locations.
The Beads fake records learning descriptions and comments. It does not supply agent selections or run identities.
The historical launch evidence hashes record Go `23132157`. The active `agents-unsupported` hash records Go `df124e7b`.
The renamed `agents-*-idle` scenarios now observe a quiet period before learning launches.
Their changed timing, defaults and state no longer match the historical Go hashes. The manifest retains those hashes without relabeling them as current proof.

## Inactivity coverage

The test-only `tests/clock_cli.zig` calls the production CLI entry point with a replaced standard `std.Io` wall clock.
Only that launcher reads `FIXTURE_NOW`. The installed executable has no test clock hook.
All assertions use CLI output, fake tool calls and persisted files, not private activity helpers.

| Scenarios | Contracts |
| --- | --- |
| `learning-idle-trigger` | First observation and 7199 seconds stay not-idle. Pi, Claude, closed Beads and main/deputy/worker inbox changes reset quiet time. File deletion, failed evidence reads and clock rollback reset it. The watcher dispatches at 7200 seconds. Unchanged quiet time never repeats a review. New progress permits a later review after 7201 seconds, starting at the dispatched cursor. |
| `learning-watchdog-output` | Actual hourly watchdog launches record their IDs. Pi and Claude transcript writes and watchdog inbox messages do not reset quiet time. Output from a replaced watchdog stays excluded. Learning dispatches at two hours despite those writes. |
| `learning-coordinator-output` | Main and deputy transcripts, tool results, and subagent output do not reset quiet time. Worker output, other homes, unrecognized deputies, and inbox progress messages still reset it. |
| `learning-nothing-reviewable` | The watcher consumes an empty window, then a window with only excluded and live sessions. Both skips advance the cursor and record exact counts in learning state and the skip log. Neither creates a Bead, terminal launch, digest, manager wake-up event or model call. An unchanged quiet period does not repeat the scan. |
| `extract-symlink-roots` | Pi and Claude root symlinks produce the same inventory as their targets. Both alias and resolved cwd exclusions skip the session. |

The admission scenario remains the primary owner of disabled, busy and policy-refusal behavior.
The inactivity scenario owns quiet boundaries and extraction-window continuity.
The watchdog scenario protects exclusions across hourly watchdog replacement.
Learning launch scenarios check that the generated brief, run record, Bead and coordinator comments agree on `report_dir`.
The directory is `<cwd>/.agents/plans/session-learning-<run id>/`. The brief names both `report.md` and `review-index.json` there.
Existing launch fixtures contain reviewable transcript records. The second-window fixture uses `std.Io.File.setTimestamps` to keep file metadata consistent with its synthetic clock.
No test launches a real worker, scans personal sessions or writes rem memory.

## Pinned Go evidence

`docs/integration-pinned-go-evidence.tsv` records each pinned scenario, its Go evidence SHA256 hash, and the contract it checks.
In standalone mode, the 17 scenarios that still use pinned names must match those hashes after normalization.
The runner rejects every mismatch, including the old pre-parity behavior. It reports the observed and required hashes.
The remaining scenarios enforce their executable assertions without a pinned hash.
Raw evidence remains in the scratch directory for inspection.

Zig leads the drop contract until `jeeves-go-sync` ports it. Seven agent scenarios
embed the changed manager and intake guides: `agents-default-idle`,
`agents-models-idle`, `agents-claude-worker-idle`,
`agents-claude-default-idle`, `agents-deputy-idle`, `agents-watchdog-idle`, and
`agents-empty-selection-idle`.
The `rex-uncertain-launch` scenario also records the changed manager prompt.
These launch scenarios have no active Go pins. Their executable assertions still run. `agents-unsupported` retains its Go pin.

Differential mode compares all 63 scenarios directly against the selected Go executable.
The current Go reference lacks inactivity admission and watchdog identity history, so it cannot pass the changed scenarios yet.
The Go port also needs source-root symlink resolution, canonical cwd exclusions, workspace-local report paths and empty-window admission.
Every difference fails. There are no skips, expected-difference exceptions, or new
normalization rules for Zig-led scenarios. Until Go follows, runs also report changed
embedded guide bytes, three-mode validation errors, and the unsupported drop flag.
Inspect each difference and report its reason. The pinned hashes do not permit
exceptions or replace that direct comparison.

## Limits

These are offline contracts, not live acceptance. In particular, fake terminal
responses cannot prove a real Rex/Herdr server, shell readiness, or authentication.
Herdr coverage checks topology and admission, not successful PTY-native startup.
Restart coverage checks refusal before dispatch, not live process replacement.
Stop coverage uses fake terminal responses and test-owned processes, not a live terminal host.
Session-learning coverage checks extraction, scheduling guards, and recorded dispatch arguments, not a running review agent.
The older optional `make compare-go` suite has additional lifecycle tests but is
not required by the standalone default gates.
