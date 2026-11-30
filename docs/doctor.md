# Check a Jeeves installation

Run `jeeves doctor` before you start a manager.
The command works without a Jeeves home.
It does not install tools or change configuration.

```sh
jeeves doctor
jeeves --home /absolute/coordination-home doctor
```

Each result starts with `ok` or `missing`.
A missing result includes a one-line repair hint.
The command continues after a failure so that you can see all missing items.
Exit status 0 means that all required installation checks passed.
Exit status 1 means that a required item is missing or unusable.
Invalid command arguments return status 2.

## Required and optional items

The required executables are the selected terminal host, selected agents, br, Node, and either jj or Git.
Doctor reports each agent role, program, executable path, model, and thinking level.
It reports manager, deputy, worker and watchdog roles.
It marks each model and thinking level as a built-in default or configuration.
An explicit empty value reports `agent default (no argument)`.
An omitted deputy selection reports the built-in manager defaults, not the configured main manager values.
An omitted watchdog selection reports the built-in worker defaults, not the configured worker values.
Managers require Claude Code. Workers default to Pi and can select Claude Code.
If both roles select Claude Code, Pi is optional.
Unknown programs and Pi managers fail the home configuration result.
See [agent selection](../src/assets/instance.md#agent-selection) for configuration and limits.
Doctor reports the backend and selection reason. It uses pinned home ownership, then an explicit `terminal.backend` choice.
Without either, it prefers an installed Rex. If only Herdr is installed, it selects Herdr.
An explicit or pinned host never falls back to another host. A conflict or an invalid choice fails.
Herdr-only installations do not need Rex. Doctor does not create or repair terminal ownership.
See [terminal selection and ownership](../src/assets/instance.md#terminal-selection-and-ownership) for runtime limits.
Doctor uses the same tool detection as initialization and runtime commands.
If jj is available, doctor prefers it. Otherwise, Git is required.
Each must answer a version request within three seconds.
Doctor uses `rex version` for Rex and `ssh -V` for SSH.
It uses `--version` for Herdr, Pi, Claude Code, br, jj, Node, Git, and rem.
The Herdr adapter targets 0.9.5 and requires public protocol 22 at runtime.
Doctor reports only the CLI version. It does not connect to a socket or check the running server protocol.
Node must report version 20.6 or later for the bridge's `--import` invocation.
Other tools have no enforced minimum version because Jeeves does not define one.
On macOS, doctor uses `dscl` to read `UserShell` for the current account.
If that lookup fails, including a permission-policy refusal, it uses `SHELL`.
If `SHELL` is empty, it uses `/bin/sh`.
A reported account shell that is missing or unusable fails the check instead of selecting another shell.
Initialization uses this same shell detection for optional login startup.
Jeeves supports macOS only.
The result reports the shell path and its source.
The shell must be executable.
Doctor does not start an interactive shell or read its startup files.

The required packages are pi-intercom and its sibling tsx loader.
The command reads their versions from `package.json`.
It requires the client, spawn, and configuration modules that the bridge imports.
It also requires `tsx/dist/loader.mjs`.
These checks establish the installed file layout, not API or broker compatibility.

When jj is available, Git is optional. Otherwise, jj is optional and Git is required.
SSH and rem are optional installation checks.
Missing optional tools do not change the exit status.
Git supports inventories of Git repositories.
SSH supports remote operation.
Session learning requires rem and its separate reviewed job configuration.
Zig is a source-build dependency, not an installed runtime dependency. Go is needed only for optional reference comparisons.

Pi worker safety extensions and Claude Code permission rules are also optional checks.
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

## Home selection and package discovery

Doctor uses the normal home selector: `--home`, then `JEEVES_HOME`, then the nearest ancestor with `config/jeeves.json`.
Without a selection or marker, it checks an existing `~/jeeves` home.
If that path does not exist, it reports the home as optional and checks the installation.
An invalid explicit selection or nearest marker is an error.
It does not try another home after that error.

For a selected home, doctor uses the existing configuration parser and path rules.
It also reports missing startup and worker fields.
Configured executable and package paths take precedence over installation discovery.
The command never prints the complete configuration or creates its state directory.
It does not query or repair the Beads ledger.

Without a configured package path, doctor inspects the Pi installation.
If `PI_CODING_AGENT_DIR` is set, it first looks in that directory's `npm/node_modules`.
Otherwise, it first looks in `~/.pi/agent/npm/node_modules`.
It then checks nearby `node_modules` and `lib/node_modules` directories of the resolved Pi and Node executables.
Initialization and doctor share this bounded package discovery.
This supports a Pi executable installed through a symbolic link.
It does not search the whole user home, run a package manager, or download dependencies.

With `JEEVES_HOST` set, doctor follows the normal remote command route.
It checks the execution host, not the caller's laptop.
Clear `JEEVES_HOST` to inspect a local installation.

## Read-only boundary and test evidence

Doctor only reads files, runs version requests, and reads the macOS account's login shell.
Each request has a time limit and retains at most 4096 output bytes.
The command removes inherited agent identity from these subprocesses and preserves the rest of the login environment.
It does not contact a terminal server, start a broker, extract assets, launch a model, create state, or change permissions.
Installed executables remain responsible for their own behavior during a version request.

A passing result does not prove that the selected terminal server is running, Claude Code supports Monitor, authentication works, or the manager has folder trust.
Those facts need separately approved runtime checks.
Package layout checks do not execute the installed TypeScript modules.
The private-broker integration suite remains the owner of bridge compatibility evidence.

The default Python CLI suite tests noisy and silent version probes against doctor's shorter deadline.
The Zig `doctor-read-only` scenario checks unchanged home and runtime files.
Agent-selection scenarios check reported roles, models, thinking levels, unsupported programs and values, and the optional Pi result for Claude workers.
These tests run executable commands with fake tools and temporary homes.

The optional pinned Go suite adds its unchanged `TestDoctor`, `TestCLI`, and `TestRemoteShellTransport` cases against Zig.
Those cases cover Rex-only, Herdr-only, both-host and neither-host installations, explicit choices, and invalid choices.
They cover missing tools, unusable executables, an old Node version, missing package files, and selected-home errors.
They also cover package discovery, configured path precedence, exit status, and unchanged HOME contents.
Permission cases cover absent, empty, malformed, user, project, local, and unrelated configuration files.
Mode and hook cases cover recognized keys, null values, unrelated hook events, and suppression of configured values in output.
Worker cases cover extension discovery, custom agent directories, explicit paths, installed packages, disabled packages, and YAML-only layouts.
A fake `dscl` tests account-shell selection, a missing account shell, and lookup failure with a `SHELL` source.
The Rex fake rejects `--version`, as the real Rex CLI does.
Remote cases include doctor in fish and sh routing checks.
See [development](development.md#standalone-and-differential-integration) for the default and optional test boundaries.
Tests use no live manager, model, broker identity, or user ledger.
