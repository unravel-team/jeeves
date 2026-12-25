# Install Jeeves

This guide takes you from a Mac without Jeeves to a working installation. A person or a coding agent can follow it from top to bottom. Each step ends with a command that shows whether the step worked.

Jeeves is one executable named `jeeves`. A Jeeves home is a private folder that holds your task ledger, reports and configuration. The manager is the interactive agent session that coordinates the work.

## Rules for a coding agent

If you are a coding agent that installs Jeeves for an operator, follow these rules:

- Do the steps in order. If a command fails, stop and show the operator the full error.
- Do not use `sudo`. No step needs it.
- Do not install a missing tool without approval from the operator. Jeeves never installs tools.
- Ask the operator before you run `jeeves init`. It adds lines to the Rex configuration in `~/.config/rex`.
- Ask the operator before you run `jeeves start`. It launches an interactive agent in a visible terminal tab.
- Do not answer a login prompt or a folder trust prompt for the operator.
- Do not run `jeeves stop` or `jeeves restart` on a manager that you did not start.
- Do not edit permission rules for Claude Code or Pi. The operator owns them.

## 1. Prepare the Mac

Jeeves supports Apple Silicon macOS only. Run this command:

```sh
uname -sm
```

The output must be `Darwin arm64`. Intel Macs and Linux are not supported.

Jeeves uses these tools. Use the installation and login procedure of each tool.

| Tool | Needed for | Required |
|---|---|---|
| [Rex and its `rex` CLI](https://www.superlogical.com/rex/docs/automate/agent-skill), Preview channel, `1.1.0-preview.2` or newer | Terminal tabs and the interactive boards | Yes |
| [Beads Rust, `br`](https://github.com/Dicklesworthstone/beads_rust) | The task ledger | Yes |
| [jj](https://docs.jj-vcs.dev/latest/install-and-setup/) | History for the Jeeves home and your projects | Yes |
| Git | Inventories of Git repositories | No |
| [Claude Code, `claude`](https://code.claude.com/docs/en/quickstart) | The default agent for every role | Yes, unless you select another agent |
| Antigravity CLI (`agy`) or [Pi, `pi`](https://pi.dev/docs/latest/quickstart) | Alternative agents for any role | No |
| `curl` and `jq` | Release downloads over public HTTPS | For the installer |
| GitHub CLI, `gh` | Release downloads from a private repository | Only for private access |
| SSH | A second Mac | No |
| rem | The optional `session_learning` plugin | No |

A release installation does not need Zig. To see which tools are present, run this command:

```sh
for tool in rex br jj git claude agy pi curl jq gh; do command -v "$tool" || echo "missing: $tool"; done
```

`jeeves doctor` repeats the required checks in step 4.

### Rex Preview with Remote Control

Install Rex from its Preview channel. The stable channel does not have the block APIs that the Jeeves boards use. Run this command:

```sh
rex version
```

The first line must show `1.1.0-preview.2` or a newer version.

Then open **Settings** in the Rex app and turn on **Remote Control**. Remote Control lets a command ask the Rex app to select a tab or a session. It is off by default. Jeeves needs it for these actions:

- A board command such as `jeeves tasks` selects its new tab for you.
- Enter or `J` on a board jumps to an agent in another Rex session.
- The Rex palette offers `Jeeves: Open Projects`, `Jeeves: Open Tasks` and `Jeeves: Open Cockpit`. Inside the cockpit, use keys 1 to 4 to switch boards.

Without Remote Control, Jeeves opens the tab but the app does not show it. Turn the setting on at each Mac where you use the boards.

### Claude Code

Claude Code is the default agent. Follow its [quickstart](https://code.claude.com/docs/en/quickstart). Then run `claude` once in a terminal and sign in. Run this command:

```sh
claude --version
```

With no configuration, Jeeves starts every role with `claude --model claude-opus-5-6 --effort medium`. Make sure that your account can use that model. Jeeves cannot test model access. To select another model or agent later, see [agent selection](src/assets/instance.md#agent-selection). You do not need Pi or Antigravity CLI.

### Beads Rust

Follow the [installation section of Beads Rust](https://github.com/Dicklesworthstone/beads_rust#installation). Then run `br --version`.

### jj

Jeeves is developed and tested with jj, so this guide requires it. Install jj with Homebrew:

```sh
brew install jj
```

If you use Cargo instead, run `cargo install --locked --bin jj jj-cli`. The [jj installation guide](https://docs.jj-vcs.dev/latest/install-and-setup/) lists other methods. Then set your name and email address, which jj writes into each commit:

```sh
jj config set --user user.name "Your Name"
jj config set --user user.email "you@example.com"
jj --version
```

You do not need to learn jj to start. Jeeves and its agents run the jj commands. jj stores its history in a Git repository, so your Git remotes and hosting continue to work.

### Optional: HTML and PDF files in Rex panes

Two separate programs show a file inside a Rex pane, so that you can read agent output without another app:

- [rex-html](https://github.com/unravel-team/rex-html) renders an HTML file.
- [rex-pdf](https://github.com/unravel-team/rex-pdf) renders a PDF file.

Jeeves works without them. Follow the README of each repository to install it.

## 2. Install the release binary

Use this step for a normal installation. To build from a checkout instead, go to step 3.

For private access to `unravel-team/jeeves`, sign in with `gh auth login`. Use an account that can read the repository. Public releases need only HTTPS and no GitHub login.

Run this command to install the latest release:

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

The command downloads `install.sh` to a temporary file and runs it. The installer does these things:

1. It selects the highest published core version (`vN.N.N`). It tries public HTTPS first, then `gh api` for private access.
2. It downloads `jeeves-N.N.N-darwin_arm64.tar.gz` and `SHA256SUMS` from the same release.
3. It compares the SHA-256 digest of the archive with `SHA256SUMS`. If they differ, it installs nothing.
4. It writes only `jeeves` to `~/.local/bin`. It does not use sudo.

The digest comparison detects a damaged download. It is not an independent signature from the publisher.

To use another directory, set `BINDIR` in the environment of the installer. The installer does not create a Jeeves home, install skills, or start agents.

If a private download fails, run `gh auth status --hostname github.com`. Make sure that your account can read the repository. Make sure that the release has an archive and `SHA256SUMS`.

### Read the installer first, or install a specific release

In a scratch directory, set `tag` to a published release:

```sh
tag=v3.1.327
```

For private access, download the script with your GitHub login:

```sh
gh api -H 'Accept: application/vnd.github.raw+json' \
  "repos/unravel-team/jeeves/contents/install.sh?ref=$tag" > install-jeeves.sh
```

For public access, use HTTPS instead:

```sh
curl --disable --proto '=https' --proto-redir '=https' -fsSL \
  "https://raw.githubusercontent.com/unravel-team/jeeves/$tag/install.sh" -o install-jeeves.sh
```

If the download fails, stop. After a successful download, read `install-jeeves.sh`. If you approve the script, run it with the same tag:

```sh
sh install-jeeves.sh "$tag"
```

### Install a release archive by hand

If you do not want to run the installer, use this procedure. In a scratch directory, download the two release files:

```sh
tag=v3.1.327
gh release download "$tag" --repo unravel-team/jeeves \
  --pattern "jeeves-${tag#v}-darwin_arm64.tar.gz" --pattern SHA256SUMS
```

Compare the digest. For this release, the command must print `jeeves-3.1.327-darwin_arm64.tar.gz: OK`:

```sh
shasum -a 256 -c SHA256SUMS
```

If the comparison fails, stop. If it passes, extract and install the executable:

```sh
tar -xzf "jeeves-${tag#v}-darwin_arm64.tar.gz" jeeves
install -d "$HOME/.local/bin"
install -m 755 jeeves "$HOME/.local/bin/jeeves"
```

## 3. Build from source instead

If you installed a release, skip this step.

A source build needs Zig 0.17.0 or newer, Make, Bash and Python 3. Its test suite also needs `br`, jj, Git, fish and sh. See the [development guide](docs/development.md#build-and-run) for details.

Use a complete clone. The build counts every commit to compute the version, so a shallow clone fails.

```sh
git clone https://github.com/unravel-team/jeeves.git
cd jeeves
make install
```

`make install` runs the checks and the tests first. Then it builds `jeeves` and writes it to `~/.local/bin/jeeves`. If a `jeeves` executable is already there, this command replaces it. To select another directory, use `make install BINDIR="$HOME/tools/bin"` instead.

## 4. Make sure that the binary works

Run this command:

```sh
jeeves --version
```

For release `v3.1.327`, the output is `jeeves 3.1.327`.

If the shell cannot find `jeeves`, add `~/.local/bin` to your shell’s `PATH`. For zsh, add this line to `~/.zshrc`:

```sh
export PATH="$HOME/.local/bin:$PATH"
```

For fish, run `fish_add_path ~/.local/bin` once. Open a new terminal and run `jeeves --version` again.

Then run doctor:

```sh
jeeves doctor
```

Doctor works without a Jeeves home. It does not install tools or change configuration. Each result starts with `ok`, `missing` or `warn`. A `missing` result includes a repair hint. A result with `(optional)` does not stop Jeeves. Pi, Antigravity CLI and rem are optional.

A passing run ends with these lines:

```text
All required checks passed. Items marked optional do not stop Jeeves.
No Jeeves home is selected. To create one, run: jeeves init
```

Exit status 0 means that every required item is present. Exit status 1 means that a required item is missing. Fix each `missing` item and run doctor again before you continue. See [doctor](docs/doctor.md) for each check and its limits.

Doctor finds tools and policy files. It cannot prove that an agent is logged in or that the agent enforces your permission rules. Read the [permission guide](docs/permissions.md) before you start an agent.

## 5. Create a Jeeves home

Save any drafts in the Rex cockpit first. Then preview the changes:

```sh
jeeves init --dry-run
```

The preview writes no files and does not contact Rex. If you approve the changes, create the home:

```sh
jeeves init
```

Init creates your private home at `~/jeeves`. It needs `br` and jj. The new home contains `config/jeeves.json`, `AGENTS.md`, `prompts/manager.md`, `projects/INDEX.md` and a new Beads ledger. Init commits this baseline to a new local repository. You do not run `br init` or `jj git init` yourself.

Init ends with the agent that every role uses and with the next three commands: `jeeves doctor`, `jeeves skill setup` and `jeeves start`. Steps 5 to 7 of this guide run them in that order.

The source root is the folder under which Jeeves looks for your repositories. Init records `~/src`. If that folder does not exist, init says so. The Local Changes and Housekeeping boards then list only the Jeeves home. To use another folder, set `repositories.root` in `config/jeeves.json`.

Init also sets up the Rex cockpit. It writes four managed Lua files to the Jeeves state directory. It appends missing lines to `init.lua` and `jeeves_cockpit.lua` in `~/.config/rex`. If Rex is running, init reloads the cockpit. Init does not start Rex, create a service, or launch a manager.

To use another location, give a path that does not exist yet:

```sh
jeeves init /absolute/new-home
```

Init refuses an existing directory that is not a Jeeves home. If you run init again on an existing home, it refreshes only the Rex cockpit.

Now run doctor for the new home:

```sh
jeeves doctor --home ~/jeeves
```

This run also shows the agent, model and thinking level for each role. A new home shows `claude`, `claude-opus-5-6 (built-in default)` and `medium (built-in default)` for all five roles. Fix each `missing` item before you continue. A passing run ends with the `jeeves start` command for this home.

Review `AGENTS.md` and `prompts/manager.md` in the new home. The [onboarding guide](docs/onboarding.md#5-create-your-jeeves-home) explains the generated files, custom source roots and agent selection.

## 6. Install the agent guides

Run these commands:

```sh
jeeves skill setup
jeeves skill status
```

`jeeves skill setup` installs the Jeeves guides for your agents and the Pi extension. `jeeves skill status` lists the installed files. To remove them later, run `jeeves skill remove`.

## 7. Start, check and stop the manager

Read the [permission guide](docs/permissions.md) before the first start. `jeeves start` opens a terminal tab in Rex and starts an interactive agent there. A coding agent must have approval from the operator for this step.

```sh
jeeves start --home ~/jeeves
jeeves status --home ~/jeeves
```

`jeeves status` shows the live manager, the recorded manager and the watcher. Start refuses a second manager for the same home. If a folder trust prompt or a login prompt appears in the manager tab, the operator must answer it.

To try a request without approving any work, run this command:

```sh
jeeves intake --no-project --title 'Review the test guide' --brief 'Ask me before making any changes.'
jeeves tasks --plain
```

To stop the manager, run this command from a terminal outside the manager tab:

```sh
jeeves stop --home ~/jeeves
```

Stop prints one JSON result. The `phase` field is `stopped`, `cleared` or `not-running`. Stop ends only the main manager. It does not end workers or deputies, and it does not change task ownership.

The installation is complete. Continue with [onboarding](docs/onboarding.md) to approve local work and review a result.

## Update

Before you upgrade to 3.1.327, remove Rex shortcuts that call retired Jeeves actions. If you use `jeeves_view_file`, [replace the shortcut](docs/cli-cockpit.md#view-a-file-from-a-terminal).

On 2.0 or later, run `jeeves update --check` to compare versions. Run `jeeves update` to install the newer release. `jeeves update vN.N.N` installs one specific release. If the release has notes, Jeeves prints them after installation.

`jeeves update` installs beside the running executable. It then refreshes the Rex cockpit, as `jeeves init` does, so save cockpit drafts first. An update does not change your home files or restart a running manager.

Use `jeeves update --json` for machine-readable output. The `release_notes` field contains the notes or `null`. To disable the daily background lookup for update notices, set `JEEVES_NO_UPDATE_CHECK=1`.

After a source build, run `jeeves init` again to refresh the Rex cockpit files.

## Upgrade from 2.0

1. While still on 2.0, stop the main watcher for each home. Stop the managed session with `jeeves --home HOME stop`. Stop any separately started watcher too.
2. Reconcile outstanding plugin jobs with their Beads and worker receipts. Finish active reviews or resolve uncertain launches from evidence. Preserve private cursors and pinned job trees.
3. Record the installed packages. Remove the old selection with the 2.0 command `jeeves plugin remove ID`. Install the 2.1 CLI. Reinstall each reviewed package, for example with `jeeves plugin install session_learning`. Do not copy a project setting as permission for unattended work.
4. Run `jeeves skill status`, then `jeeves skill setup`. Inspect any edited file yourself. Restart your host. In Claude Code or Pi, use `/jeeves:plugin`. In agy, use the CLI. See [host support](docs/plugins.md#manage-plugins-from-a-session).
5. Check `jeeves --home HOME plugin status ID` and review the home configuration. To allow unattended work, run `jeeves --home HOME plugin schedule enable ID` as the main operator, then restart the watcher. To revoke the grant, use `schedule disable ID`. Session enablement is not a schedule grant.

## Upgrade from 1.x

1. Stop the 1.x watcher. Finish active reviews and reconcile outstanding Beads with their terminal receipts.
2. Preserve the old configuration, private cursor, skip records, job evidence, and output. A poll does not prove progress.
3. Run the installer from step 2 of this guide. Do not run `jeeves update` from 1.x. Its embedded installer expects three executables. Review any old helpers the installer reports. It does not remove them.
4. Install the official packages you need with `jeeves plugin install spring_cleaning` or `jeeves plugin install session_learning`. Core updates leave plugins unchanged.
5. Review `config/plugins/session_learning.json`, source roots, workspace, persona, and policy digest. Record an explicit `initial_since` from the last proven processed boundary or a deliberate operator choice. Do not copy grants or replay the old window.
6. Run `jeeves skill status` before `jeeves skill setup`. For the spring guide, run `jeeves skill setup spring_cleaning/spring-clean`. Inspect edited or obsolete loaders separately. Do not overwrite operator prompts.
7. Run `jeeves --home HOME plugin run session_learning check` for one check. To allow automatic reviews, run `jeeves --home HOME plugin schedule enable session_learning`.

## If a step fails

| Symptom | Next action |
|---|---|
| The installer cannot find a release or the repository | Make sure that a release exists and that your account can read it. For private access, run `gh auth status --hostname github.com`. |
| The installer reports a SHA-256 mismatch | Nothing was installed. Run the installer again. If the mismatch repeats, stop and report it. |
| `jeeves` is not found after installation | Add `~/.local/bin` to the `PATH` of your shell. See step 4. |
| Doctor reports a required item as missing | Use its repair hint, then run doctor again. Jeeves never installs the missing tool. |
| `jeeves status` or a board command reports that Rex is not running or not reachable | Open the Rex app, then run the command again. |
| Init refuses a directory | Use a path that does not exist yet. Inspect a partial home before you try again. Do not delete it blindly. |
| A command reads the wrong home | Jeeves uses `--home`, then `JEEVES_HOME`, then the nearest parent folder with `config/jeeves.json`, then `~/jeeves`. |
| Start reports a duplicate, a held identity or a lock | Inspect the existing manager tab. Do not start another manager and do not remove a lock file. |

The [onboarding guide](docs/onboarding.md#12-troubleshoot-without-expanding-authority) has a longer list.
