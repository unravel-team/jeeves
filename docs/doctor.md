# Check a Jeeves installation

Run `jeeves doctor` before you start a manager.
The command works without a Jeeves home.
It does not install tools or change configuration.

```sh
jeeves doctor
jeeves --home /absolute/coordination-home doctor
```

Results start with `ok`, `missing`, or `warn`. A warning does not change the exit status.
A missing result includes a one-line repair hint.
The command continues after a failure so that you can see all missing items.
Exit status 0 means that all required installation checks passed.
Exit status 1 means that a required item is missing or unusable.
Invalid command arguments return status 2.

A passing run ends with `All required checks passed. Items marked optional do not stop Jeeves.`
With a selected home, the last line is the `jeeves start` command for that home. With no home, it names `jeeves init`.
A failing run ends with an error that tells you to fix each missing item that is not optional.
The `--json` output has no such lines. Read its `status` field.

## Required and optional items

The required executables are Rex, the selected agents, br, and either jj or Git.
Doctor reports each agent role, program, executable path, model, and thinking level.
It reports manager, deputy, worker, reviewer and watchdog roles. The project reviewer defaults to Claude independently of the worker.
It marks each model and thinking level as a built-in default or configuration.
An explicit empty value reports `agent default (no argument)`.
Deputies inherit the manager selection. Watchdogs inherit the worker selection.
Every role supports Claude Code, Antigravity CLI, and Pi. Doctor requires Pi only when a role selects it.
Unknown programs fail the home configuration result.
See [agent selection](../src/assets/instance.md#agent-selection) for configuration and limits.
Doctor reports whether the home has a pinned Rex server, explicitly names `rex` in `terminal.backend`, or uses automatic detection.
Other backend values fail the check. Doctor does not create or repair terminal ownership.
See [terminal selection and ownership](../src/assets/instance.md#terminal-selection-and-ownership) for runtime limits.
Doctor uses the same tool detection as initialization and runtime commands.
If jj is available, doctor prefers it. Otherwise, Git is required.
Each must answer a version request within three seconds.
Doctor uses `rex version` for Rex and `ssh -V` for SSH.
If the Rex version check passes, doctor reads `rex skill status --json` for the selected agents.
If Rex cannot confirm a current loader, doctor prints a warning. Agents can read `rex skill show` without setup.
Operators can preview optional changes with `rex skill setup --dry-run`. Doctor never runs setup.
It uses `--version` for Pi, Claude Code, br, jj, Git, and rem.
Doctor reports only the CLI version. It does not connect to a socket or check the running server protocol.
On macOS, doctor uses `dscl` to read `UserShell` for the current account.
If that lookup fails, including a permission-policy refusal, it uses `SHELL`.
If `SHELL` is empty, it uses `/bin/sh`.
A reported account shell that is missing or unusable fails the check instead of selecting another shell.
Initialization uses this same shell detection for optional login startup.
Jeeves supports macOS only.
The result reports the shell path and its source.
The shell must be executable.
Doctor does not start an interactive shell or read its startup files.

Intercom uses local mailboxes. Doctor does not write to them.

When jj is available, Git is optional. Otherwise, jj is optional and Git is required.
SSH and rem are optional installation checks.
Missing optional tools do not change the exit status.
Git supports inventories of Git repositories.
SSH supports remote operation.
Core does not require either first-party plugin. Run `jeeves --home HOME plugin info session_learning --json` to inspect the package and its grants. Learning requires rem and a reviewed job in `config/plugins/session_learning.json`.
Zig is a source-build dependency, not an installed runtime dependency. Go is needed only for optional reference comparisons.

Pi worker safety extensions and Claude Code permission rules are also optional checks.
With no home selected, doctor makes these checks for the built-in default agent only, which is Claude Code.
With Claude Code for both the worker and watchdog, doctor omits the unrelated Pi safety extension result.
The Claude permission result applies to the manager and any Claude workers.
Missing results include a fix pointing to [the permission guide](permissions.md).
Doctor checks recognizable Pi damage-control files and Claude policy evidence in user or selected-home configuration files.
Claude evidence includes nonempty allow/ask/deny lists or the presence of `autoMode`, `permissions.defaultMode`, or `hooks.PreToolUse` keys.
The result names the kind it finds, not the configured values.
Key presence does not prove that a mode or hook is valid, active, or protective.
It does not print rule contents or load extension code.
A policy YAML without an installed extension does not pass the worker check.
An `ok` result is file evidence, not proof of effective permissions or enforcement.
Custom equivalent extensions and other policy sources require manual review.
See the permission guide for exact detection limits and example files.

## Home selection

Doctor uses the normal home selector: `--home`, then `JEEVES_HOME`, then the nearest ancestor with `config/jeeves.json`.
Without a selection or marker, it checks an existing `~/jeeves` home.
If that path does not exist, it reports the home as optional and checks the installation.
An invalid explicit selection or nearest marker is an error.
It does not try another home after that error.

For a selected home, doctor uses the existing configuration parser and path rules.
It also reports missing startup and worker fields. It expects `AGENTS.md`, `prompts/manager.md`, and `projects/INDEX.md` to be files and `.beads` to be a directory.
If you set `memory.skill_path`, the path must point to a file. Relative paths start at the selected home.
Doctor checks these paths without reading their contents or replacing your edits.
Configured executable paths take precedence over installation discovery.
The command never prints the complete configuration or creates its state directory.
It does not query or repair the Beads ledger.


With `JEEVES_HOST` set, doctor follows the normal remote command route.
It checks the execution host, not the caller's laptop.
Clear `JEEVES_HOST` to inspect a local installation.

## Read-only boundary and test evidence

Doctor only reads files, runs version and Rex skill status requests, and reads the macOS account's login shell.
Each request has a time limit and retains at most 4096 output bytes.
The command removes inherited agent identity from these subprocesses and preserves the rest of the login environment.
It does not contact a terminal server, extract assets, launch a model, create state, or change permissions.
Installed executables remain responsible for their own behavior during a version request.

A passing result does not prove that the Rex server is running, Claude Code supports Monitor, authentication works, or the manager has folder trust.
Those facts need separately approved runtime checks.
The intercom integration test checks messaging with private mailboxes.

The default Python CLI suite tests noisy and silent version probes against doctor's shorter deadline.
The Zig `doctor-read-only` scenario checks unchanged home and runtime files.
Agent-selection scenarios check reported roles, models, thinking levels, unsupported programs and values, and the optional Pi result for Claude workers.
These tests run executable commands with fake tools and temporary homes.

The optional pinned Go suite adds its unchanged `TestDoctor`, `TestCLI`, and `TestRemoteShellTransport` cases against Zig.
They cover missing tools, unusable executables, configured paths, selected-home errors, exit status, and unchanged HOME contents.
Permission cases cover absent, empty, malformed, user, project, local, and unrelated configuration files.
Mode and hook cases cover recognized keys, null values, unrelated hook events, and suppression of configured values in output.
Worker cases cover extension discovery, custom agent directories, explicit paths, installed packages, disabled packages, and YAML-only layouts.
A fake `dscl` tests account-shell selection, a missing account shell, and lookup failure with a `SHELL` source.
The Rex fake rejects `--version`, as the real Rex CLI does.
Remote cases include doctor in fish and sh routing checks.
See [development](development.md#standalone-and-differential-integration) for the default and optional test boundaries.
Tests use no live manager, model, mailbox identity, or user ledger.
