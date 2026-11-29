# Get started with Jeeves

This guide takes you from a new installation to reviewing a worker's result.
It describes Jeeves 0.4, with Rex as the default terminal host and Herdr as an alternative.
The [Herdr section](#optional-herdr-terminal-host) explains its first-launch requirements and safety limits.
Follow steps 1 through 9 for the first local workflow. Deputies and a second Mac are optional.

Jump to [requirements](#2-prepare-the-mac), [installation](#3-install-jeeves-and-run-doctor), [home creation](#5-create-your-jeeves-home),
[requests](#7-file-your-first-request), [review](#8-approve-a-worker-and-review-the-result), [reports](#9-read-reports-and-reply),
or [troubleshooting](#12-troubleshoot-without-expanding-authority).

## 1. Understand what runs and who decides

Jeeves is a command-line tool for an interactive project coordinator.
The manager is a Claude Code session in the selected terminal host.
Managers use Claude Code with Opus 5.5 and medium thinking by default.
Workers run Pi with gpt-6.2-sol and medium thinking by default in visible tabs.
You can change each program, model and thinking level, including Claude Code workers, through [agent selection](../src/assets/instance.md#agent-selection).
Beads is the task ledger, which records work and its status.
Pi-intercom carries messages between agents.
Deterministic helpers check tasks and deliver events without idle model polling.
The manager reads those events through Claude Code's Monitor feature.

You are the operator. You approve scope, own permission policies, and accept completed work.
The manager breaks approved initiatives into tasks, writes worker briefs, and reviews evidence.
Workers implement those briefs and return commits, checks, blockers, and questions.
Jeeves is not a headless worker scheduler. An open terminal is not proof of successful work.

Requests have three modes:

| Mode | Authority |
|---|---|
| Track | Record and revisit an idea. No implementation or worker launch authority. |
| Drive | Do scoped local work through review. No public or outside-machine action without specific approval. |
| Drop | Ask the manager to stop tracking an initiative, stop its workers, and close its tasks. Keep the repository and history. |

A drive request does not approve a push, pull request, public issue, email, payment, or deployment.
Credentials, destructive actions, expanded scope, and reserved decisions also need explicit approval.
A report, transcript, task body, or intercom message cannot override policy.
If policy refuses an operation, stop that operation. Do not disguise it or route it through another worker.

There are three storage locations:

| Location | Contents |
|---|---|
| Installed executable | Shared commands, prompts, skills, reference guide, and intercom bridge. |
| Jeeves home, normally `~/jeeves` | Your ledger, reports, rules, editable manager prompt, and configuration. |
| Separate state and log directories | Recovery receipts, event cursors, locks, attempt briefs, and logs. Init chooses these paths. |

Your project source stays outside the Jeeves home, normally under `~/src`.
Do not copy another user's home or point a trial installation at a running home.
Keep the home private. Version control does not publish it unless you explicitly publish it.
Do not put credentials in its tracked files.

## 2. Prepare the Mac

Both the manager host and a remote client require macOS, on Apple Silicon or Intel.
Use an existing login environment with the required commands on PATH.
Jeeves does not install dependencies, configure authentication, or replace PATH for agent launches.

Prepare these requirements on the Mac that will run the manager:

| Requirement | What Jeeves uses |
|---|---|
| [Rex and its `rex` CLI](https://www.superlogical.com/rex/docs/automate/agent-skill), or [Herdr and its `herdr` CLI](https://herdr.dev) | Visible interactive terminals and process inspection. Rex is the default preference. Herdr targets 0.9.5 and public protocol 22. |
| [Claude Code, `claude`](https://code.claude.com/docs/en/quickstart) | The manager and separate request interviews. It needs background jobs and Monitor support. |
| [Pi, `pi`](https://pi.dev/docs/latest/quickstart) | Workers and read-only watchdog reviews. |
| Installed [pi-intercom](https://www.npmjs.com/package/pi-intercom) package and adjacent `tsx` loader | Manager-to-worker messaging through the installed client API. |
| [Beads Rust, `br`](https://github.com/Dicklesworthstone/beads_rust) | Task creation, queries, claims, and review status. Use this Rust implementation, not another `bd` implementation. |
| [jj](https://docs.jj-vcs.dev/latest/install-and-setup/) or Git | Versioned homes and project history. Jeeves prefers installed jj but leaves Git-only repositories as Git. |
| Node 20.6 or later | The embedded TypeScript intercom bridge. |
| [GitHub CLI, `gh`](https://cli.github.com) | Authenticated release installation. Your account needs repository access while it is private. |

Use each tool's own installation and authentication procedure.
Use a Node version that also meets your installed Pi version's requirements.
Doctor enforces only the bridge's Node 20.6 minimum, not every dependency's minimum.
Review your selected host's agent skill and integration setup before delegating terminal operations.
Only the operator approves installation of those integrations. Jeeves does not install them.
Make sure that Claude Code and Pi can run interactively with your chosen model access.
Keep credentials in those tools' supported credential stores, not a Jeeves brief.
The selected terminal host must use your working login environment.
Use compatible pi-intercom package files as described in [the package contract](../src/assets/instance.md#intercom-package-contract).
A passing version request alone does not prove broker compatibility.

Zig and Go are not required for a release installation.
SSH is required only for a second Mac. rem is required only for optional session learning.
If you need to build before a release exists, see [development](development.md).

## 3. Install Jeeves and run doctor

The one-line installer requires this installer on GitHub and a release built from this source.
This documentation does not assert that a Zig release is available.
Older published tags can still contain the Go implementation.
If the required release is unavailable, ask the maintainer or use the approved source-build procedure.
The project is licensed under the [GNU General Public License](../LICENSE), version 3 or (at your option) any later version.
SPDX-License-Identifier: `GPL-3.0-or-later`.

If your installed GitHub CLI needs authentication, run:

```sh
gh auth login
```

Review [what the installer does](release.md#install-or-upgrade), then run:

```sh
gh api repos/unravel-team/jeeves/contents/install.sh -H 'Accept: application/vnd.github.raw' | sh
```

The script detects the Mac architecture and downloads the latest release through `gh`.
It compares the archive with its SHA-256 checksum and installs only `~/.local/bin/jeeves`, without sudo.
It creates no home, skill installation, service, or agent session.
Checksums detect mismatched downloads. They do not authenticate the publisher independently of GitHub.

If policy requires scripts to run by path, download and review the script first:

```sh
gh api repos/unravel-team/jeeves/contents/install.sh -H 'Accept: application/vnd.github.raw' > install-jeeves.sh
chmod +x install-jeeves.sh
./install-jeeves.sh
```

If the installer reports that `~/.local/bin` is absent, use your shell's normal PATH setup.
Then run:

```sh
jeeves --version
jeeves --help
jeeves doctor
```

Doctor checks tools, package files, the login shell, and recognizable permission evidence.
It does not create a home, contact a terminal server, start a broker, launch an agent, or repair anything.
A required failure returns exit status 1 and a repair hint. Fix it before continuing.
Optional failures do not change the exit status. Read the permission warnings anyway.
Doctor cannot prove authentication, folder trust, effective policy, or Monitor support.
See [doctor](doctor.md) for the exact checks and limits.

Repeating the installer upgrades the executable only. It does not restart running managers.
Review any running-home switch separately. Never run two manager versions against one state directory or broker identity.

## 4. Review permissions before starting agents

Read [the permission guide](permissions.md) and its linked starter examples.
They are review material, not approved policy for your Mac.
Jeeves never installs, edits, or relaxes Claude rules or Pi safety extensions.
Only the operator installs reviewed policy through each agent's supported workflow.
Do not replace stronger existing rules with the examples.

The manager needs approved access to its ledger, reports, project folders, version control, and visible worker launches.
Workers need approved access to their assigned working copies and checks.
Do not grant unrestricted shell access or permission-bypass modes to avoid prompts.
Review code before approving scripts or Makefile targets. A command name does not limit what its implementation does.

Make sure that Claude loads the intended permission sources and that Pi loads the intended safety extension.
Test harmless denials against disposable files, not real credentials or real publication endpoints.
A damage-control YAML file alone does not install a Pi extension.
Doctor's `ok` safety result means recognizable file evidence, not proven enforcement.
If folder trust appears during first startup, you must inspect and answer it. The agent must not answer for you.

## 5. Create your Jeeves home

For the default home, run:

```sh
jeeves init
```

If `~/jeeves` does not exist, initialization creates it.
It requires `br` and either jj or Git. It detects the operator name and runtime tools.
Missing runtime tools produce warnings, not automatic installation.
Init still warns about a missing Rex even on a Herdr-only Mac. Doctor checks the selected backend instead.
It creates a new ledger, commits a neutral baseline, and leaves an empty jj change or clean Git worktree.
Ordinary initialization creates no service and launches no manager.

The generated files include:

- `config/jeeves.json`, with home-specific identity and separate state and log paths.
- `AGENTS.md`, with directions to the local operator prompt.
- `prompts/manager.md`, with editable repository setup and review procedures.
- `projects/INDEX.md`, with an empty Unread table.

Read the generated prompt before delegating work.
Only an authenticated `gh` account login enters the default owned-account list.
Detected organization memberships appear separately. Membership does not approve setup commits or establish repository write permission.
Unknown ownership gets local exclusions and no setup commit.
An upgrade does not overwrite your editable prompt.

If you need a different home or source root, choose it before initialization:

```sh
jeeves init /absolute/new-home
jeeves init --source-root /absolute/source-tree /absolute/another-new-home
```

These are alternatives, not commands to run after creating `~/jeeves`.
Flags go before the positional path. `--source-root` changes the project tree, not the home location.
The source layout is `<source-root>/<org>/<repo>/<repo>.root`, with sibling `<repo>.<name>` working copies.
There is no need to write a JSON configuration from scratch.

Initialization refuses every existing destination, including an empty directory.
If creation fails partway, inspect the partial home. Do not delete it or retry blindly.
It does not merge, import, or repair an existing home.

If Jeeves defaults do not match your accounts, edit `agents` in your new home's `config/jeeves.json` before starting a manager.
To leave the choice of model and thinking level to each agent, merge this section into that file:

```json
{
  "agents": {
    "manager": { "model": "", "thinking": "" },
    "deputy": { "model": "", "thinking": "" },
    "worker": { "model": "", "thinking": "" },
    "watchdog": { "model": "", "thinking": "" }
  }
}
```

Each empty value tells Jeeves not to pass that flag to the agent. The default programs stay the same.
See [agent selection](../src/assets/instance.md#agent-selection) for other choices.

Select the new default home explicitly for the next check:

```sh
jeeves --home ~/jeeves doctor
```

For a custom home, replace `~/jeeves` in this guide with its actual path.
Put `--home` before the command.
Selection uses `--home`, then `JEEVES_HOME`, then the nearest ancestor with `config/jeeves.json`.
With none of these, it uses an existing `~/jeeves`.
An invalid explicit home or nearest marker fails without selecting another home.

### Optional Herdr terminal host

If Herdr is your chosen interactive terminal host, use it instead of Rex.
With no explicit choice or existing ownership, Jeeves prefers installed Rex and otherwise selects installed Herdr.
If both hosts are installed, choose Herdr by editing the new home's `config/jeeves.json` before the first launch.
Add this top-level field without replacing the rest of the file:

```json
"terminal": {"backend": "herdr"}
```

Run `jeeves --home ~/jeeves doctor` again.
Its `terminal backend` check reports the backend and reason: automatic detection, `explicit terminal.backend`, or `pinned ownership`.
It checks the selected CLI's version. A passing doctor does not prove a running or compatible server.
An explicit choice never falls back to the other host after an error.

Before the first `start`, use Herdr's own workflow to enter an existing local Herdr pane.
That pane must supply `HERDR_ENV=1`, `HERDR_PANE_ID`, and an absolute `HERDR_SOCKET_PATH`.
Do not invent these values to imitate a caller pane.
Run the step 6 commands from that pane with Herdr 0.9.5 on its existing PATH.
Jeeves never runs bare `herdr` or attaches to, starts, or stops a Herdr server.
It uses the caller-selected server and records backend/server ownership in the home's private state directory.
Later helpers can use that recorded server outside the pane. A conflicting backend or server is an error.
Do not delete ownership records to force a switch.

For Herdr, `start --open-app` fails before terminal effects.
A Herdr-only login service cannot bootstrap the first server. Use manual startup for the first workflow.
If startup leaves `terminal-pending.json`, inspect the recorded pane and launch evidence before another attempt.
Jeeves blocks further launches rather than sending more input after an uncertain dispatch.
A launcher marker proves execution of the launcher, not a ready model or completed work.
Read [terminal selection and ownership](../src/assets/instance.md#terminal-selection-and-ownership) for recovery limits.
The [module map](layout.md) records implementation owners.
The [integration test guide](integration-tests.md#limits) separates automated evidence from live acceptance.

### Optional login start

For a new home, `--start-at-login` offers service installation after initialization:

```sh
jeeves init --start-at-login /absolute/new-login-home
```

This is an alternative initialization, not a way to update a home you already created.
Jeeves asks before writing a LaunchAgent under `~/Library/LaunchAgents/` and loading it.
Declining leaves the home usable without a service.
`--start-at-login --yes` approves that effect without a prompt. Use it only for an intentional unattended installation.
Loading can start the manager immediately, not just at the next login.
The job uses your account login shell and the selected home, without a KeepAlive restart loop.
If loading fails, inspect the named plist and home before retrying.
For an already initialized home, use manual startup. There is no command to retrofit this initialization option.

## 6. Start the first manager

After you approve an interactive manager launch, run on the manager Mac:

```sh
jeeves --home ~/jeeves start
jeeves --home ~/jeeves status
jeeves --home ~/jeeves tasks
```

For Rex, open its application yourself to view the session.
The optional `start --open-app` form also opens the configured Rex application. Herdr rejects this flag.
Startup creates or reuses one matching Claude Code manager in the selected host.
It does not send input to a reused manager.
Do not rename the manager tab or add unrelated panes. Recovery depends on exact terminal and process evidence.
If Claude asks for folder trust or authentication, review the prompt yourself.
Do not change policy just to get past it.

The manager reads your home instructions and starts the watcher and intercom listener as background jobs.
It also starts Monitors for events and report edits.
Before reporting ready, it runs `tasks`, reads each active Bead, and inspects each recorded worker's process and a short screen capture.
Its short ready message names the running helpers, gives one line per active worker, and lists follow-up work.
Inbox triage, worker repairs, and authorized launches wait for the first event or operator message after ready.
Deputies leave inbox triage to the main manager.
A helper that exits is inspected and restarted during startup.
A held lock or identity, or repeated helper failure, stops startup with a not-ready report.
The manager uses later events for process checks, not sleeps inside tool calls.
`status` reports `running` only with a matching live manager and watcher.
A terminal receipt or `launched` phase alone is not a health result.
`existing-unmanaged-claude` means a matching manager exists without the required watcher evidence.
Read the startup errors before another attempt. After an ambiguous launch, a tab can already exist.

`tasks` shows Ready, Active, Inbox, and Revisit sections.
A new home can have no work in all four sections. That is not a startup failure.
Active includes ongoing tasks from other actors and shows the owner.
For program input, use `status --json` or `tasks --json` instead of parsing the tables.

## 7. File your first request

File from your project's working directory. The selected home determines the ledger, not the project.
The manager cannot see the conversation in which you formed the idea.
Include the goal, context, full paths, prior decisions, allowed scope, and acceptance checks.
Do not include credentials or rely on a transcript that can expire.

### Use tell-jeeves from an agent

Read the bundled skill without installing anything:

```sh
jeeves skill show tell-jeeves
```

To install the bundled skills into Pi's default user skill directory, run after approving that local write:

```sh
jeeves skill setup --target ~/.pi/agent/skills
```

If you use a custom Pi agent directory, select its actual skills directory instead.
Setup also installs the maintenance guides. It uses managed links and an adjacent `<target>.jeeves-assets` directory.
It refuses unrelated files, links, or edited managed content. A conflict can leave earlier guides installed.
Do not overwrite an existing skill to silence that error.
Use an explicit target for Claude or another supported skill directory, as described in [the reference](../src/assets/instance.md#bundled-skills-and-worker-briefs).

In an agent that loads the skill, ask it to tell Jeeves about your request.
Say whether to track the idea, drive the local task, or drop an initiative.
“Stop tracking X” or “drop X” maps to `--drop`.
If you use more than one home, name the intended home.
Answer the skill's questions about outcome, paths, authority, and acceptance.
The skill files one self-contained request, returns its ID and mode, and stops. It must not start implementation.

### Use intake directly

If your `VISUAL` or `EDITOR` setting opens an editor and waits for it to close, run:

```sh
jeeves --home ~/jeeves intake
```

Intake prefers `VISUAL`, then `EDITOR`. If neither is set, it fails.
Use your editor's waiting invocation, not its no-wait option.
The template contains `mode:`, `title:`, `project:`, and `brief:`.
It defaults to drive. If you want no execution authority, choose track.
Write the brief, save, and close the editor to file.
An unchanged draft, empty title, or empty brief cancels without filing.
An edit, parse, or filing error retains a private draft and prints its path.
Inspect the error before retrying because a request can already exist.

For a small track request without a project, use the flag form:

```sh
jeeves --home ~/jeeves intake --track --no-project \
  --title 'Consider a local review helper' \
  --brief 'Goal: Decide later whether a review helper is useful. Done means: Ask me whether to begin. Do not implement.'
```

For an authorized local exercise, use a disposable project with this drive request:

```sh
jeeves --home ~/jeeves intake --drive --project /absolute/disposable-project \
  --title 'Document the local test command' \
  --brief 'Goal: Add a short note about the existing local test command. Read the project instructions first. Change documentation only. Run its existing checks. Stop for review. No tool installation, remote writes, or deployment.'
```

Replace the project path with an existing, reviewed working copy before filing.
With no project flag, intake infers the nearest jj or Git root.
An existing sibling `.root` working copy replaces an inferred sibling workspace path.
Use `--project PATH` for an explicit destination or `--no-project` to suppress inference. Do not combine them.
Flag intake requires a title, nonempty brief, and exactly one of `--track`, `--drive` or `--drop`.
To stop tracking an initiative, file a drop request with the same options:

```sh
jeeves --home ~/jeeves intake --drop --project /absolute/project \
  --title 'Drop the project' --words 'Stop tracking this project' \
  --brief 'Stop tracking this initiative. Keep the repository and reports.'
```

Intake only files the request. It never launches, stops or closes anything itself.
The manager asks about unclear matches and routes deputy-owned initiatives to their deputy.
It verifies the workers, stops them, and closes their tabs and the initiative's open tasks.
It records your words as the closure reason and adds a final progress entry.
The repository, reports and Beads history stay in place.

For a longer brief, `--brief -` reads stdin. `--words` preserves the original request verbatim as optional metadata.

All flag examples return a request ID and create an inbox record. None launches work or adds `jeeves:ready`.
The manager reads the request, searches for an existing initiative, and records where it routes the request.
Track stays non-executable. The manager records a revisit date, normally two days later unless you agreed otherwise.
Drive becomes small tasks only within the approved scope. Ready work also needs the `jeeves:ready` label, no assignee, and no blocker.

For a longer conversation, after the manager's terminal session exists, run:

```sh
jeeves --home ~/jeeves new 'Discuss a documentation task'
```

This opens a separate Claude Code interview tab. It files one request and stops.
It does not replace the manager or start the requested work.

## 8. Approve a worker and review the result

There is no `approve` command or automatic acceptance button.
Approval is an explicit conversation with the manager, bounded by your permission policy and recorded task scope.
Before a worker launch, review the outcome, exact working copy, checks, and exclusions.
Pass a readable tab title such as `--title "Review storage tests"` to `jeeves worker launch`.
Without a title, the tab uses the worker name. Use that name for `worker stop`.
Rex uses the working directory name as the session label. For `atlas/atlas.root` and `atlas/atlas.review`, it uses `atlas`.
Use `--session NAME` to select a different Rex session. If no session matches, the worker opens in the first tab of a new session.
If several labels match exactly, launch stops without choosing one. Herdr keeps workers in the coordination workspace.
For example: “Drive the documentation task in this working copy. Use a visible Pi worker. Local commits only. Stop for my review.”
Do not use this wording to expand a track request silently. Explicitly approve its change to drive first.

The manager renders a worker brief and opens the visible Pi tab.
The brief names the coordinator, task, working directory, acceptance checks, and rules.
A worker must not start nested agents or drive other terminals.
Only one editing worker uses a working copy at a time.
Independent tasks can use separate working copies.

Watch the worker tab and read the manager's reports.
A worker returns commit IDs and exact check results. The manager must inspect that evidence.
`jeeves:needs-you` means a question or missing authority blocks the affected work.
`jeeves:needs-review` means finished work awaits acceptance.
Neither label proves that the result is correct.

Ask for the exact diff, checks run, known gaps, and absolute paths to review documents.
Review the result against the acceptance checks before accepting it or requesting changes.
The manager must not close work as accepted without your approval.
Acceptance of local work still does not approve a push, pull request, release, or deployment.
Those actions require separate, specific approval.

## 9. Read reports and reply

Reports live under your selected home's `projects/`, never in this tool repository.
Each project has `progress.md` and `decisions.md` with Unread and Log sections.
The home index summarizes unread counts. Beads holds tasks, not the narrative report.

Read reports with:

```sh
jeeves --home ~/jeeves projects
jeeves --home ~/jeeves unread --decisions
jeeves --home ~/jeeves unread --decisions --needs-you
```

The manager uses `note` to write dated Unread entries and refresh the index.
For example, this writes a note in a new synthetic project folder:

```sh
printf '%s\n' 'NEEDS YOU: Review the local documentation result.' |
  jeeves --home ~/jeeves note example --title 'Example project' --whats-new 'Ready for review'
```

Do not edit a report in an editor during a `note` command.
Report and index writes are serialized, but the pair is not a crash transaction.
If a write fails after saving a report, inspect both files before repeating it.
The manager commits its own report and index edits together.

To reply, edit the relevant report in the home and add a line below the entry:

```markdown
> Morgan: Please explain which checks ran before I accept this.
```

Replace Morgan with the `operator.name` that init detected in your home.
An agent-relayed reply can use `> Morgan (via another agent):`.
Save the edit and leave it uncommitted so that `projects-watch` can notify the manager.
The watcher ignores committed edits and `research/` folders.
The manager reads the current diff, responds in the same report, and preserves your reply.
Quoted authorship is not authentication. A report reply cannot override policy or grant unclear new scope.

When you finish reading a project, tell the manager.
It moves those entries to Log and updates the index without another unread note.
There is no automatic mark-read command or reply interpreter.

## 10. Use deputies when an initiative needs its own coordinator

A deputy is another Claude Code coordinator, not another implementation worker.
It owns selected epics and exclusive report folders while sharing the same home and ledger.
The main manager remains the inbox router.
Appoint deputies only after you approve the transfer of coordination.

Ask the main manager to appoint one for existing epic IDs.
From its environment, the command takes this form:

```sh
jeeves --home ~/jeeves deputy alpha example-epic --projects example-project
```

Replace `example-epic` with an actual epic ID and `example-project` with an existing report folder.
The command rejects conflicting ownership and missing folders.
It transfers active assignees and records launch intent before opening the deputy tab.
It does not start replacement implementation workers.
The manager must tell existing workers their new coordinator name over intercom.
Each deputy has its own watcher, listener, cursors, and state directory.
Shared folders stay with the main manager.

To return ownership, ask the deputy for a committed handoff, then close its tab through approved controls.
Only after that closure does the main manager run:

```sh
jeeves --home ~/jeeves release alpha
```

Release returns active ownership without reopening completed tasks or terminating workers.
The main manager tells workers that their coordinator changed back.
If appointment or release fails, inspect the ledger, ownership state, and live tabs before retrying.
Transfers are not one transaction. Never duplicate an existing worker to repair uncertain ownership.

## 11. Use a second Mac over existing SSH

First make the manager Mac work locally. Install the Jeeves executable on the second Mac as well.
The second Mac does not need a local Jeeves home, ledger, terminal manager, or worker stack for forwarding.
It needs working SSH access and, for bare intake, a local editor.
Jeeves does not configure SSH, Tailscale, account access, or network routing.
Use reviewed absolute paths from the manager Mac.

The examples below use sh-style environment syntax on the second Mac:

```sh
export JEEVES_HOST='operator@example-host'
export JEEVES_REMOTE_BIN='/absolute/remote-bin/jeeves'
export JEEVES_HOME='/absolute/remote-coordination-home'
export JEEVES_REMOTE_SHELL=fish
jeeves tasks
jeeves status
jeeves unread
jeeves intake --track --no-project --title 'Review later' --brief 'Record this idea only. Ask me before any implementation.'
```

Replace every synthetic destination before running these commands.
For fish on the second Mac, use `set -gx NAME VALUE` instead of `export NAME=VALUE`.
`JEEVES_REMOTE_SHELL` must match the existing SSH login shell on the manager Mac: fish by default, or sh.
It selects quoting, not a new shell. It does not describe the second Mac's local shell.

With `JEEVES_HOST` nonempty, operational commands run on the manager Mac.
`--home` overrides `JEEVES_HOME` and names a remote path.
Help, version, and skill commands stay local. Clear `JEEVES_HOST` before inspecting a local installation with doctor.
Bare intake finishes the second Mac's editor before SSH files the request remotely.
`new` opens its interview through the manager Mac's selected terminal backend, not a terminal on the second Mac.

Caller project paths map relative to each Mac's HOME.
If layouts differ, use an explicit manager-Mac `--project` path or `--no-project`.
Intake records caller provenance as supplied evidence, not verified identity or additional permission.
After an SSH failure, inspect the remote ledger before retrying.
SSH exit status 255 does not prove that filing failed. The request can already exist.
Never file a local substitute or blindly repeat an ambiguous request.
See [remote operation](../src/assets/instance.md#run-ordinary-commands-over-existing-ssh) for streams, path rules, and local-only exceptions.

## 12. Troubleshoot without expanding authority

| Symptom | Next action |
|---|---|
| Installer cannot find a release or repository | Make sure that the first release exists and your `gh` account has access. See [release troubleshooting](release.md#install-or-upgrade). |
| `jeeves` is not found after installation | Inspect the installer warning and your shell's PATH setup for `~/.local/bin`. Do not replace the agent's PATH. |
| Doctor reports a required item as missing | Use its repair hint, then rerun doctor. Jeeves never installs the missing tool. |
| Doctor passes but an agent stops | Inspect authentication, folder trust, Monitor support, and effective policy. Doctor does not prove them. |
| Init refuses a directory | Use a new, nonexistent destination. Inspect partial work rather than overwriting or deleting it. |
| A command reads the wrong home | Inspect `--home`, `JEEVES_HOME`, and the nearest marker. An invalid explicit choice does not fall back. |
| Status shows `existing-unmanaged-claude` | Inspect the manager tab and helper startup errors. Do not start another manager to repair a missing watcher. |
| Startup reports duplicates, held identity, or a lock | Inspect the existing process and terminal evidence. Do not take over an identity or remove a lock by filename. |
| A request exists but work does not start | Read the inbox triage and task authority. Track, inbox, blocked, and review-held work are not executable readiness. |
| Intake fails after creation | Use the request ID in the error. Ask the manager to read it instead of filing another copy. Retained drafts can contain private text. |
| A report reply does not wake the manager | Make sure that the edit is saved, uncommitted, outside `research/`, and in the owning manager's folder. Inspect its report Monitor. |
| SSH fails after a request | Inspect remote effects before retrying. A failed connection does not prove that filing failed. |
| A safety rule refuses an operation | Stop the affected operation and ask the operator with the command, rule, and reason. Continue unrelated work. Never alter policy. |

For a manager context reset, use the [guarded restart procedure](../src/assets/instance.md#restart-the-main-manager).
It requires a nonempty committed handoff and exact live process evidence. Do not substitute another `start` for an uncertain restart.
For stale local work or cleanup questions, read the [maintenance inventories](../src/assets/instance.md#maintenance-inventories).
Inventories do not approve deletion, tab closure, fetching, or publication.
Optional [session learning](../src/assets/instance.md#session-learning) requires a separate reviewed job and rem setup. Init does not enable it.

## Evidence and limits

The onboarding workflow is checked with the CLI's existing process suites, temporary homes, and fakes.
They exercise installer downloads, doctor, init, service approval, manager startup, requests, reports, deputies, and remote routing.
Installer checks use fake GitHub responses. Launches use fake Rex or Herdr and test-owned PTY shells.
Remote checks use fake SSH and actual fish/sh parsing.
Intercom integration uses the installed package with a private synthetic broker.
No live model, real SSH connection, host service, installed host binary, or existing Jeeves home changes during these checks.
These tests do not prove agent judgment, effective permission enforcement, or a live first-run experience.
Read [the integration contracts](integration-tests.md) for the standalone and differential coverage map.
For exact flags and recovery behavior, use [the command reference](../src/assets/instance.md) or `jeeves skill show instance-guide`.
