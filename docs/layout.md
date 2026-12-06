# Zig port module layout

Reference: Go commit `23132157dcefcfeee8c2ac4f503b9ef83657dffc`, exported from committed jj files with `--ignore-working-copy` on 2026-11-17.
The port implements both Rex and Herdr. No live terminal acceptance is implied.

## Shared contracts

The executable and its public messages use the name `jeeves`.
`main.zig` owns process entry and output. `cli.zig` parses arguments without filesystem or child-process effects.
`usage.zig` holds supported command usage text. `terminal.zig` detects stdout width.
`signals.zig` notifies cancellation. `child.zig` retains child ownership through canceled waits.
`template.zig` renders the bundled manager prompt. `unicode_ranges.zig` contains generated terminal-width data.
`runtime.zig` holds one allocator, I/O handle, inherited environment and user-facing diagnostic.
`errors.zig` maps internal errors to readable reasons. Filesystem owners retain the operation and path.
`json_order.zig` sorts Go-style map keys without changing nested struct field order.
`instance.zig` resolves a home and configuration. It does not create state during read-only queries.
`process.zig` owns child execution and identity cleanup. `state.zig` owns private directories, locks and durable atomic replacement.
Domain modules receive an `Instance`. They do not rediscover a home or replace PATH.

Each command owns an arena. Long-running commands must use a scoped arena per poll, not retain every response until exit.
Results returned across a scope must be copied into the caller's allocator.
State paths and JSON field names remain the Go contracts. Do not add Zig-specific state migrations.
The output-before-cursor ordering allows replay after interruption, never skipped acknowledged bytes.

## Go-to-Zig ownership map

All layers in this map are implemented and integrated.
Domain files own their behavior, with small shared routing edits. No registration framework is needed for a fixed CLI.

| Go source | Zig owner | Layer |
|---|---|---|
| `cmd/jeeves/main.go` | `main.zig`, `cli.zig`, `usage.zig` | L1, routing edits by later layers |
| `cmd/jeeves/table.go`, `views.go`, `terminal.go` | `table.zig`, `views.zig`, `terminal.zig` | L1 |
| `internal/harness/agents.go` | `agents.zig` | Shared agent protocol, role validation, model/thinking argv and session IDs |
| `internal/harness/worker_intercom.go` | `worker_intercom.zig` | Worker messaging scope and owner lifetime |
| `internal/harness/instance.go` | `instance.zig`, `process.zig` | L1 |
| `internal/harness/detection.go` | `process.zig`, `detection.zig` | L1/L5 |
| `internal/harness/state.go` | `state.zig` | L1 |
| `internal/harness/tasks.go` | `tasks.zig` | L1 |
| `internal/harness/watch.go` | `watch.zig`, `events.zig` | L1 |
| `internal/harness/start.go` | `start.zig` | L1 |
| `internal/harness/terminal{,_selection,_rex,_guides}.go` | `terminal_host.zig` | Terminal integration |
| `internal/harness/terminal_herdr.go` | `terminal_herdr.zig` | Terminal integration |
| `internal/harness/terminal_herdr_launch.go` | `terminal_herdr_launch.zig` | Terminal integration |
| `internal/harness/terminal_inventory.go` | `terminal_inventory.zig` | Terminal integration |
| `internal/harness/deputies.go` | Ownership queries in `tasks.zig`, mutations in `deputies.zig` | L1/L3 |
| `internal/harness/assets.go`, `assets/*` | `assets.zig`, `assets/*` | L2 |
| `internal/harness/skills.go`, `cmd/jeeves/guides.go` | `skills.zig` | L2 |
| `internal/harness/intake.go`, `cmd/jeeves/request.go` | `intake.zig` | L2 |
| `internal/harness/intake_editor.go` | `intake_editor.zig` | L2 |
| `internal/harness/remote.go` | `remote.zig`, inherited-stream execution in `transport.zig` | L2 |
| `internal/harness/reports.go`, `cmd/jeeves/reports.go` | `reports.zig` | L3 |
| `internal/harness/projects_watch.go` | `projects_watch.zig` | L3 |
| `cmd/jeeves/ownership.go` | `deputies.zig` | L3 |
| `internal/harness/restart.go` | `restart.zig` | L3 |
| `internal/harness/watchdog.go` | `watchdog.zig` | L3 |
| `internal/harness/inventory.go` | `inventory.zig` | L4 |
| `internal/harness/vcs.go`, `git_worktrees.go`, `workspaces.go` | `vcs.zig`, `workspaces.zig` | L4 |
| `internal/harness/local_changes.go` | `local_changes.zig` | L4 |
| `internal/harness/spring_clean.go` | `spring_clean.zig` | L4 |
| `internal/harness/spring_{agents,coverage,other,processes,repository,signatures,transcripts,usage,walk}.go` | correspondingly named `spring_*.zig` | L4 |
| `internal/harness/spring_{credentials,prefilters,providers}.go` | `spring_credentials.zig` | L4 |
| `internal/harness/session_learning.go`, `cmd/jeeves/session_learning.go` | `session_learning.zig` | L4 |
| `internal/harness/session_extract.go` | `session_extract.zig` | L4 |
| `internal/harness/init.go`, `operator_prompt.go`, `cmd/jeeves/init.go` | `initialize.zig`, pure options in `cli.zig` | L5 |
| `internal/harness/doctor.go`, `doctor_permissions.go`, `cmd/jeeves/doctor.go` | `doctor.zig`, `doctor_permissions.zig` | L5 |
| `cmd/jeeves/*_test.go`, `cmd/jeeves/testdata/*` | unchanged process suite through `JEEVES_TEST_BINARY`, plus `scripts/test-*.py` | owning layer |
| root version/build helpers | `build.zig`, `VERSION`, `scripts/release.sh` | existing scaffold/L5 |
| `docs/embed.go` | Compile-time `@embedFile` in asset owner | L2/L5 |

L2 keeps structured request input separate from argument parsing in `intake.zig`.
`intake_editor.zig` collects a local draft before either local filing or remote transport.
`transport.zig` passes streams through and gives canceled interactive children three seconds to exit before forced cleanup.
`intercom_broker.zig` routes local messages. `intercom_wire.zig` defines the versioned JSON frames.
The native listener uses the same per-instance, per-deputy, and per-worker state paths as Go.
`worker_intercom.zig` scopes only messaging, not task ownership or manager commands.
It hashes the home path and worker session into a short private directory name.
Its owner watcher races the listener or event reader through `Io.Select` and joins cancellation before cleanup.
The listener waits for the event lock before removing worker state. Manager and deputy state remain intact.
`agents.zig` supplies the Claude `exec` wrapper and local listener instructions for watchdog, learning, and rendered worker commands.
`remote.zig` refuses worker intercom or events before SSH. Pi workers use the same broker through the bundled `src/assets/jeeves-pi.ts` extension.

L3 implements `reports.zig`, `projects_watch.zig`, `deputies.zig`, `restart.zig`, and `watchdog.zig`.
`cli.zig` parses command arguments without process or filesystem effects.
`main.zig` checks remote routing before local dispatch. `events.zig` saves each stream’s inode and byte offset. `projects_watch.zig` saves the reported edit fingerprint in `projects-watch-seen.json`.
`startLocked` is shared by startup and restart, both under `startup.lock`.
`stop.zig` ends the main manager without a replacement. It reuses the identity check and teardown that `restart.zig` owns.
The projects watcher, restart, and skills share VCS selection through `vcs.zig`.
The full unchanged deputy lifecycle and Git-only inventory tests pass on the integrated line.

Keep tests at observable CLI, filesystem and process boundaries. Shared fixture helpers can live in `scripts/`. They must not create production flags or exports solely for tests.

## Terminal host contracts

`terminal.zig` still owns output width, not terminal host control.
`terminal_host.zig` owns the fixed two-host boundary, normalized topology, selection, ownership pin, Rex transport, and backend-specific guidance.
A launch returns one group, tab and pane. If the adapter cannot identify all three, the launch intent stays open. Rex resolves the pane of a new session against its session snapshot. Herdr uses its verified launcher record. The host keeps the provider payload separate for interview output.
`terminal_herdr.zig` owns public CLI envelopes, a bounded Unix-socket ping, socket-qualified group IDs, and strict process evidence.
`terminal_herdr_launch.zig` owns login-shell admission, private launchers, dispatch markers, and the shared unresolved-launch brake.
`terminal_inventory.zig` discovers running local Herdr servers for read-only inventory. It cannot retarget lifecycle mutations.
Startup, restart, deputies, watchdog, interviews, learning, watching, and inventory retain their domain decisions.
They use normalized records rather than Herdr response fields.
The two known hosts do not need a plugin registry or a public interface.
Herdr errors suppress argv and arbitrary server text because those can contain prompts or credentials.

## L4 maintenance contracts

`inventory.zig` owns typed tab, issue, and report evidence. `workspaces.zig` owns dynamic workspace records and both jj and Git worktree evidence.
`vcs.zig` shares read-only commands, containment, and repository-tree validation with `local_changes.zig` in core.
`plugins/<id>/src/` contains each package’s implementation. Neither package imports core. `plugins/common/` contains only neutral helpers. `plugins/` holds each package manifest, entry point, and assets. `plugin_release.zig` resolves releases and checks their digests. `plugin_archive.zig` checks and stages archives. `plugin_runtime.zig` stores the home switch and private job state. `plugin_worker_job.zig` records intent before it starts a worker. `plugins/session_learning/src/learning_hook.zig` uses the public `activity --json` command to decide whether to request a review. `session_extract.zig` reads explicit transcript roots and writes private output.

Under `plugins/spring_cleaning/src/`, `spring_clean.zig` owns deadlines, errors, section routing, and the final safe JSON encoding.
Go decodes the redacted report into untyped maps before output. Zig sorts every object at that final decode step, including summaries and nested item records.
`spring_walk.zig` separates ordinary no-follow repository walks, canonicalized linked agent roots, and bounded size estimates.
`spring_coverage.zig` discovers sources once. `spring_transcripts.zig` decodes each record once for credentials and usage.
`spring_credentials.zig` owns fixed-format byte scanners, precision filters, provider hints, and fingerprint-only findings.
`spring_repository.zig` annotates those findings without snapshots or index mutation.
`spring_signatures.zig` uses four workers and one canonical-program cache. Process discovery remains separate in `spring_processes.zig`.

## L5 setup and packaging contracts

`doctor.zig` diagnoses installation and selected-home evidence without creating state.
`doctor_permissions.zig` reports only recognized file and key presence. It never loads extensions or prints policy contents.
`process.zig` bounds version probes across pipe collection and process exit. `child.zig` drains excess output while retaining a bounded prefix.

`initialize.zig` validates required creation tools before effects and refuses existing destinations.
It embeds the unchanged operator prompt, creates a minimal home and baseline commit, and preserves partial-failure evidence.
Only its login route writes a one-shot LaunchAgent, after operator approval. Runtime parsing stays in `cli.zig`.

`make release` runs `make check` and `make test` before `scripts/package-release.py` creates one local Apple Silicon macOS archive.
`scripts/test-release.py` owns their public archive, checksum, architecture, and native embedded-metadata contracts.
No network installer, tag creation, publication, or host installation belongs to release.
See [integration tests](integration-tests.md) for test ownership.
