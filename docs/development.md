<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
<!-- Copyright (C) 2026 Unravel.tech, Vedang Manerikar -->
# Develop Jeeves

Use macOS, Zig 0.17.0 or later, Make, Bash, Python 3, and complete repository history.
Make reads the minimum Zig version from `build.zig.zon` before it runs Zig commands.
If Zig is missing or too old, Make stops with the found version, required version, and an upgrade command.
On Homebrew systems, run `brew upgrade zig` to upgrade an existing installation.
The comparison uses numeric major, minor, and patch components. Development and build suffixes do not affect it.
For example, `0.17.0-dev.123+abc` satisfies a `0.17.0` minimum, but `0.16.0-dev.123+abc` does not.
Use jj for version control, or Git for a Git-only checkout.
The executable and Zig integration runner use only the Zig standard library.
Read [AGENTS.md](../AGENTS.md) before changing the implementation.

## CLI output

Run `jeeves version` or `jeeves --version` to read the local version. Help and version do not contact a remote host.
If an option value starts with a dash, attach it to the option with `=`. For example, use `--title=--draft`.
A single `-` can still select standard input where the command supports it.

Commands with `--json` write one object to standard output. The first field is `status`.
On success, its value is `ok`. Read worker lists from `workers` and local changes from `repositories`.
Tasks and manager status keep their named fields.
On failure, the second field is `message`. The status is `usage_error` for invalid arguments (exit 2) or `runtime_error` for execution failures (exit 1).
Text mode sends diagnostics to standard error. If a pipe reader closes standard output, the command exits successfully.

## Build and run

The full default test suite requires `br`, jj, Git, fish, and sh.
Runtime supports jj or Git. The full development suite exercises both and requires both.
Tests use temporary homes, temporary skill targets, fake Rex/Herdr/SSH, test-owned shells, and a private intercom broker.
They do not use live terminals, real SSH connections, models, personal ledgers, or host services.
Targets never download dependencies or install tools.

From this checkout, run:

```sh
make doctor
make init
make format
make check
make test
make build
./bin/jeeves --version
./bin/jeeves --help
```

`make doctor` diagnoses the build tools. It is separate from the installed CLI's `jeeves doctor`.
`make init` compiles the dependency-free project. It does not create a Jeeves home.
`make check` requires formatted Zig source and compiles the CLI, unit tests, and integration runner without installing them.
`make test` runs Zig tests, CLI process contracts, maintenance contracts, version contracts, installer contracts, plugin contracts, and isolated integration scenarios.
The installer tests use a fake GitHub CLI and temporary HOME. They never replace the host executable.
`make build` repeats check and test before writing the `ReleaseSafe` executable to `bin/jeeves`.
`make ci` runs check and test without network access. `make test-all` runs the default test suite.
`make dev ARGS='--version'` runs a development build.

Build artifacts and the Zig compilation cache stay in ignored local directories.
Make forces `ZIG_LOCAL_CACHE_DIR` to this checkout's `.zig-cache/`.
`make clean` removes generated executable artifacts and retains the cache.
`make clean-cache` removes only the project cache and refuses a symlink at that path.
No check replaces manual review for private content, credentials, or permission rules.

For an explicitly approved installation, `make install` writes only the binary to `~/.local/bin/jeeves`.
Use `make install BINDIR=/absolute/path/to/bin` for another destination.
If `BINDIR` is not set, `PREFIX` selects the parent installation directory.
`make uninstall` removes only the selected executable without building.
Neither operation installs services or restarts managers. Never run install as a test against the live destination.
The [release installer](release.md#offline-test-boundary) tests replacement under disposable homes instead.

## Standalone and differential integration

`make test-integration` runs the 63 Zig scenarios without a Go checkout or executable.
Each scenario owns separate homes, state, logs, and fake tools.
Read [integration contracts](integration-tests.md) for the assertions, pinned evidence, and remaining limits.
The integration suite uses a test-only launcher around the real CLI entry point.
When a fixture supplies `FIXTURE_NOW`, the launcher replaces only the standard `std.Io` wall clock.
The installed executable has no clock flag or environment override.
Build the two optional packages with `zig build spring-cleaning` and `zig build session-learning`. Neither target installs into your home. Run `scripts/test-release.py` to build and validate all archives in a temporary directory.

The learning tests use fake session files, Beads and terminal hosts. They do not read personal sessions or write memory.
Read [the inactivity contract](../src/assets/instance.md#session-learning) for signals, exclusions and approval requirements.

Compilation alone does not prove execution on another architecture.

## Version and release behavior

`VERSION` stores the release major and minor numbers. Make adds the full Git HEAD commit count as its patch number.
In a colocated jj repository, HEAD excludes the current working change.
In a non-colocated jj workspace, the version script resolves the Git store and committed `@-` revision.
With `VERSION` set to `2.0`, a history with 12 commits produces `jeeves 2.0.12`.
The installed executable never queries version control.
For the same `VERSION`, a direct `zig build` reports `jeeves 2.0.0-unknown` unless you supply `-Dversion`.
Make refuses release builds from shallow history or archives. It never substitutes a partial count.

`make major` and `make minor` change only `VERSION` without committing.
`make release` repeats check and test, then writes separate core and plugin archives with checksums under `dist/`.
It does not tag, push, publish, install, or deploy.
Read [the release procedure](release.md) before any separately approved publication.

## Design and boundaries

Learning activity uses the pinned Zig standard library's directory walker, file metadata, JSON reader, sorting, SHA-256 and `std.Io` clock.
`learning_activity.zig` supplies only domain rules: combine independent activity signals, exclude launch-identified watchdog output, and consume one quiet period.
The standard library has no session-learning activity policy. Executable integration tests own those rules.
The extractor resolves configured source roots with `std.Io.Dir.realPathFileAlloc` before walking.
`Dir.openDir` supports iteration and follows a root symlink by default. The extractor still uses non-following file metadata inside the tree to avoid traversing descendant symlinks.
Working-directory exclusions use the existing `canonicalFuture` helper, which resolves the longest existing ancestor with the same standard-library API. This also covers deleted working directories below a symlinked ancestor.

Read [the module map](layout.md) for current implementation owners and [the command reference](../src/assets/instance.md) for behavior.

The binary owns reusable code, prompts, skills, and synthetic fixtures.
Each home owns its user's ledger, reports, rules, configuration, jobs, and concrete LaunchAgents.
Never copy private home content into fixtures or develop against a running home.
Installation, switch-over, live terminal checks, and publication require separate approval.
