# Jeeves

Jeeves coordinates coding agents on your Mac. A manager records your requests in Beads, a task tracker. It gives approved work to agents in visible terminal tabs. You set the limits, review the changes, and accept the result.

## Install

Use an Apple Silicon Mac (`darwin_arm64`). For private access to `unravel-team/jeeves`, sign in with `gh auth login` using an account that can read the repository. Public releases need only HTTPS and no GitHub login.

Paste this command to install the latest release:

```sh
sh -c '
  set -e
  f=$(mktemp)
  clean() { rm -f "$f"; }
  trap clean 0
  export GH_HOST=github.com GH_PROMPT_DISABLED=1
  api=repos/unravel-team/jeeves/contents/install.sh
  if command -v gh >/dev/null && gh auth status --hostname github.com >/dev/null 2>&1; then
    gh api -H "Accept: application/vnd.github.raw+json" "$api" >"$f"
  else
    curl --disable --proto "=https" --proto-redir "=https" -fsSL \
      -H "Accept: application/vnd.github.raw+json" "https://api.github.com/$api" -o "$f"
  fi
  sh "$f"
'
```

The installer checks the archive against `SHA256SUMS`. It installs `jeeves`, `jeeves-spring-clean`, and `jeeves-session-learning` in `~/.local/bin` without sudo. If that directory is not on your `PATH`, add it before running `jeeves --version`.

See the [installation guide](docs/install.md) to inspect the script, install a specific version, or build from source.

## Quick start

On the manager Mac, install Rex or Herdr for terminal tabs. Install Beads Rust (`br`), jj or Git, and your agent CLI. Jeeves supports Claude Code, Antigravity CLI (`agy`), and Pi for every role. Jeeves 1.1 includes native intercom for local messages and a bundled Pi extension. Intercom needs no separate Node.js service or package.

1. Run `jeeves doctor`. Fix any required failures. Read the [permission guide](docs/permissions.md) before you start an agent. Doctor checks for tools and policy files, not whether your agent enforces the rules.
2. Run `jeeves init` to create your private home at `~/jeeves`. The directory must not already exist. Review the generated manager instructions and agent choices there.
3. Run `jeeves skill setup` to install the bundled agent guides and the Pi extension. This does not start a manager.
4. When you are ready to launch the manager, run `jeeves start`. Run `jeeves status` to check the manager and its watcher.

To try a request without approving work, run this command:

```sh
jeeves intake --track --no-project --title 'Review the test guide' --brief 'Ask me before making any changes.'
```

Run `jeeves tasks` to see the request. See [onboarding](docs/onboarding.md) to approve local work and review a result.

## Update

Run `jeeves update --check` to compare versions. Run `jeeves update` to install it. Jeeves shows progress. If the release has notes, Jeeves prints them after installation. An update does not restart a running manager.

## Commands and guides

- `jeeves --help` lists the commands. The [command and home reference](src/assets/instance.md) explains their options.
- [Doctor](docs/doctor.md) explains the checks and how to fix missing prerequisites.
- [Intercom](docs/intercom.md) explains how agents exchange messages.
- [Development](docs/development.md), [integration tests](docs/integration-tests.md), and [releases](docs/release.md) cover building, testing, and packaging Jeeves.
- The [architecture guide](docs/architecture/README.md) and [module map](docs/layout.md) describe how the parts fit together.

## Bundled skills

Run `jeeves skill show NAME` to read `tell-jeeves`, `housekeeping`, `local-changes`, or `spring-clean` without installing files. `jeeves skill status` lists the managed files. `jeeves skill remove` removes them. Keep each skill command paired with its bundled guide. Test installation and ownership checks through the executable.

## License

[GNU General Public License, version 3 or later](LICENSE) (`GPL-3.0-or-later`). See [NOTICE](NOTICE) for the Unicode data terms.

Copyright (C) 2026 Unravel.tech, Vedang Manerikar
