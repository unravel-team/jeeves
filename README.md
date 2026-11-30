# Jeeves

Jeeves helps you coordinate project work through interactive agents.
A manager tracks requests in Beads and delegates all approved execution work to workers in visible terminal tabs, including work on Jeeves itself.
All roles default to Claude Code with Opus 5.5 and medium thinking. Every role can use `claude`, `agy`, or `pi`. Session learning uses the worker selection. Jeeves starts `agy` with `--mode auto` for edits and safe commands. Review your agent permissions before the first launch.
You review the results and control permissions. Jeeves is not a headless agent scheduler.
The CLI uses Zig 0.17.0 and its standard library. A release installation does not need Zig or Go.
Optional [session learning](src/assets/instance.md#session-learning) checks for sessions to review after two hours without activity.
The watcher detects inactivity and skips empty review windows without model calls.
When sessions need review, it starts one visible worker. Reports stay in ignored `.agents/plans/session-learning-<run>/` under the worker's directory. Learning stays disabled until the operator approves it.

## Start here

Read [the onboarding guide](docs/onboarding.md) for requirements, installation, your first manager, requests, review, reports, deputies, and a second Mac.
Jeeves runs only on Apple Silicon macOS. It uses Rex or Herdr as the terminal host.
When both are installed, Jeeves prefers Rex. Herdr targets version 0.9.5 and public protocol 22.
Read [terminal selection and ownership](src/assets/instance.md#terminal-selection-and-ownership) before the first launch.

Install Rex or Herdr, Beads Rust (`br`), and your chosen agent CLI. Use your own tool accounts.
Follow the [pinned installation procedure](docs/release.md#install-or-upgrade). For private releases, sign in with `gh auth login`. Public releases need no login. After installation, run `jeeves update --check` to compare versions or `jeeves update` to upgrade.
The installer verifies the archive checksum and installs all three commands under `~/.local/bin` without sudo.
It does not install dependencies, create a home, change permissions, or start agents.
For script review and a pinned version, see [installation details](docs/release.md#install-or-upgrade).
For a source build, see [development](docs/development.md).

After installation, follow [onboarding](docs/onboarding.md) to run `jeeves doctor`, review permissions, and create your own home with `jeeves init`.
Use your own tool logins. Do not copy another operator's Jeeves home, ledger, reports, or configuration.

Before starting agents, read [the permission guide](docs/permissions.md).
Track requests grant no work authority. Drive requests permit scoped local work through review, not pushes, publication, or deployment.
To stop tracking a project, say “stop tracking X” or “drop X”, or file `jeeves intake --drop`.
Use the same title, brief, words and project options as track or drive.
Intake only files the request. The manager handles worker shutdown and task closure while keeping the repository and history.
An agent message or report cannot override your policies.

## Documentation

- [Onboarding](docs/onboarding.md): Follow the path from a new installation to reviewing a result.
- [Command and home reference](src/assets/instance.md): Read command behavior, defaults, configuration, and recovery limits.
- [Doctor](docs/doctor.md): Diagnose missing tools without starting a manager.
- [Permissions](docs/permissions.md): Review operator-owned policies and starter examples.
- [Development](docs/development.md): Build, test, and install from source.
- [Releases](docs/release.md): Inspect installation details and the separately approved maintainer procedure.
- [Architecture and detailed design](docs/architecture/README.md): Review diagrams, storage formats, component contracts, and known limits.
- [Module map](docs/layout.md): Find implementation owners and boundaries.
- [Integration tests](docs/integration-tests.md): Read the offline test contracts and their limits.

The executable embeds prompts, skills, the command reference, and the native intercom broker.
The reference link above points to the same source that `jeeves skill show instance-guide` prints.
Your Jeeves home holds your ledger, reports, rules, and configuration. None belongs in this tool repository.

## License

See [NOTICE](NOTICE) for the terms that cover the Unicode ranges derived from Go.

The project is licensed under the [GNU General Public License](LICENSE), version 3 or (at your option) any later version.
`SPDX-License-Identifier: GPL-3.0-or-later`.

Copyright (C) 2026 Unravel.tech, Vedang Manerikar

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program. See [LICENSE](LICENSE). If not, see
<https://www.gnu.org/licenses/>.

## Bundled skills

`jeeves skill show NAME` prints a guide without installing files or selecting a home.
The bundled skills are `tell-jeeves`, `housekeeping`, `local-changes`, and `spring-clean`.
`jeeves skill setup` installs small loaders in `~/.agents/skills` and `~/.claude/skills`.
User setup also installs the bundled Pi extension in `~/.pi/agent/extensions/jeeves-pi/`. Run `jeeves skill show jeeves-pi` to inspect its source.
Jeeves loads the extension on Pi launches even without setup. Setup does not start a listener or broker.
Each loader tells the agent to run `jeeves skill show NAME` for the full guide.
Use `jeeves skill status` to inspect the installation and `jeeves skill remove` to remove it.
Add `--project` to manage skills in the current directory, or `--target PATH` for one custom skills directory.
An explicit `--home` renders a guide for that instance. `prompt show worker-brief` always resolves an instance.
Keep each skill command paired with its bundled guide. Test installation ownership and refusal through the executable.

## Test limits

Automated tests use disposable homes and fake terminal hosts. They do not prove live authentication, permission enforcement, or agent judgment.
Installation, a running-instance switch, and release publication each require separate operator approval.
