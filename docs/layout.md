# Source layout

All paths in this guide are relative to `src/` unless noted otherwise.

## Command routing and state

`cli.zig` parses arguments. `main.zig` dispatches commands, and `usage.zig` supplies command-specific help. `remote.zig` routes remote operations over SSH. `instance.zig` resolves the selected home and deputy scope.

`tasks.zig` queries Beads. `views.zig` presents task and status reports through `table.zig`. `intake.zig` files requests. `intake_editor.zig` collects a local draft before local or remote filing.

`intercom_client.zig` sends client requests. `intercom_wire.zig` defines the JSON frames, `intercom_broker.zig` routes them, and `intercom_listener.zig` records incoming messages. Worker messaging uses its own scope. It does not change task ownership.

`start.zig`, `stop.zig`, and `restart.zig` manage the main manager. Startup and restart share the startup lock. `deputies.zig` manages ownership transfers, and `workers.zig` launches and tracks workers.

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

## Inventory and plugins

`inventory.zig` owns typed tab, issue, and report evidence. `workspaces.zig` owns dynamic workspace records and both jj and Git worktree evidence.
`vcs.zig` shares read-only commands, containment, and repository-tree validation with `local_changes.zig` in core.
`plugins/<id>/src/` contains each package’s implementation. Neither package imports core. `src/common/` contains only neutral helpers. `plugins/` holds each package manifest, entry point, and assets. `plugin_release.zig` resolves releases and checks their digests. `plugin_archive.zig` checks and stages archives. `plugin_runtime.zig` stores the home switch and private job state. `plugin_worker_job.zig` records intent before it starts a worker. `plugins/session_learning/src/learning_hook.zig` uses the public `activity --json` command to decide whether to request a review. `session_extract.zig` reads explicit transcript roots and writes private output.

Under `plugins/spring_cleaning/src/`, `spring_clean.zig` owns deadlines, errors, section routing, and the final safe JSON encoding.
The inventory command sorts the keys in each report object before output.
`spring_walk.zig` separates ordinary no-follow repository walks, canonicalized linked agent roots, and bounded size estimates.
`spring_coverage.zig` discovers sources once. `spring_transcripts.zig` decodes each record once for credentials and usage.
`spring_credentials.zig` owns fixed-format byte scanners, precision filters, provider hints, and fingerprint-only findings.
`spring_repository.zig` annotates those findings without snapshots or index mutation.
`spring_signatures.zig` uses four workers and one canonical-program cache. Process discovery remains separate in `spring_processes.zig`.

## Setup and packaging

`doctor.zig` diagnoses installation and selected-home evidence without creating state.
`doctor_permissions.zig` reports only recognized file and key presence. It never loads extensions or prints policy contents.
`process.zig` bounds version probes across pipe collection and process exit. `common/child.zig` drains excess output while retaining a bounded prefix.

`initialize.zig` checks required creation tools before effects and refuses existing destinations.
It embeds the unchanged operator prompt, creates a minimal home and baseline commit, and preserves partial-failure evidence.
Only its login route writes a one-shot LaunchAgent, after operator approval. Runtime parsing stays in `cli.zig`.

`make release` runs `make check` and `make test` before `scripts/package-release.py` creates separate local Apple Silicon macOS archives for core and the bundled plugins.
`scripts/test-release.py` owns their public archive, checksum, architecture, and native embedded-metadata contracts.
No network installer, tag creation, publication, or host installation belongs to release.
See [integration tests](integration-tests.md) for test ownership.
