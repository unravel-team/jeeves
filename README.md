# Jeeves

Jeeves coordinates coding agents on your Mac. A manager records your requests in Beads, a task tracker. It gives approved work to agents in visible terminal tabs. You set the limits, review the changes, and accept the result.

[Watch the Jeeves 3.1 launch video on YouTube](https://youtu.be/xz_qFjS2d6Y).

[![Play the Jeeves 3.1 launch video](https://img.youtube.com/vi/xz_qFjS2d6Y/hqdefault.jpg)](https://youtu.be/xz_qFjS2d6Y)

## Install

Point your agent to https://github.com/unravel-team/jeeves/blob/main/INSTALL.md to install Jeeves.

If the repository is private for you, the link needs a GitHub login that your agent does not have. Let the agent read the file with the GitHub CLI instead:

```sh
gh api -H 'Accept: application/vnd.github.raw+json' repos/unravel-team/jeeves/contents/INSTALL.md
```

To install it yourself, follow [INSTALL.md](INSTALL.md). It covers the requirements, the release installer, a source build, your first Jeeves home and the first manager start. Jeeves needs an Apple Silicon Mac.

If you run 1.x, follow the [upgrade checklist](INSTALL.md#upgrade-from-1x) before installing. Do not use the 1.x update command.

## Quick start

On the manager Mac, install Rex from its Preview channel for terminal tabs, and turn on Remote Control in the Rex settings. Install Beads Rust (`br`), jj, and your agent CLI. To show HTML and PDF files in Rex panes, you can also install [rex-html](https://github.com/unravel-team/rex-html) and [rex-pdf](https://github.com/unravel-team/rex-pdf). Jeeves supports Claude Code, Antigravity CLI (`agy`), and Pi for every role. With no configuration, every role uses Claude Code with the model `claude-opus-5-6` at `medium` thinking. Jeeves includes native intercom for local messages and a bundled Pi extension. Messages wait in local mailboxes, even for offline peers. Use `jeeves intercom list` to find peers and `jeeves events --follow` or `--wait` to receive messages. No listener daemon is needed.

1. Run `jeeves doctor`. Fix any required failures. A passing run ends with `All required checks passed.` and the next command. Read the [permission guide](docs/permissions.md) before you start an agent. Doctor checks for tools and policy files, not whether your agent enforces the rules.
2. Run `jeeves init` to create your private home at `~/jeeves`. If you already have a home, init refreshes Rex without changing your home files. Init ends with the next three commands for the new home. Review `AGENTS.md` and `prompts/manager.md`. Init leaves the `agents` section out of `config/jeeves.json`. Built-in choices apply unless you add overrides.
3. Run `jeeves doctor --home ~/jeeves` to check the new home and see the agent selected for each role. Fix any required failures.
4. Run `jeeves skill setup` to install the Jeeves guides and the Pi extension. Run `jeeves skill status` to see the installed files.
5. When you are ready to launch the manager, run `jeeves start`. Run `jeeves status` to check the manager and its watcher.

`rex skill show` prints the terminal guide without setup. If you want its optional loader or hooks, preview `rex skill setup --dry-run` before running `rex skill setup`.

To try a request without approving work, run this command:

```sh
jeeves intake --no-project --title 'Review the test guide' --brief 'Ask me before making any changes.'
```

Run `jeeves tasks` to see the request. See [onboarding](docs/onboarding.md) to approve local work and review a result.

Jeeves keeps idle projects in Beads and `projects/` without reminders. To resume work, tell the manager what you authorize. To request closure, use `jeeves intake --drop`.

## Rex cockpit

Interactive boards require Rex `1.1.0-preview.2` or newer.

Rex is a hard dependency of Jeeves. Rich views live in Rex blocks.
The intentionally minimal `--plain` fallback lasts only while the Rex
custom-block APIs are in preview. Use `--json` for scripts.

Save cockpit drafts before running `jeeves init` or `jeeves update`.
Both refresh the managed Lua files, append missing lines to the local Rex
configuration and reload the running cockpit. Neither starts Rex.
After a local build, run `jeeves init` again. Use `jeeves init --dry-run`
to preview changes or `jeeves doctor` to check the files.

The Rex command palette has three Jeeves actions. **Jeeves: Open Projects**
and **Jeeves: Open Cockpit** both open a new tab on Projects.
**Jeeves: Open Tasks** focuses an open Work board or opens a new Tasks tab.

In a local Rex terminal, each board command opens a new tab with keyboard focus.
Press `q` at the top level to return to the original terminal. Enable Remote Control for automatic tab selection.
Run `jeeves projects`. Only unread report entries count here. Enter opens the same unread reports as `jeeves projects NAME`.
Press `f` for project files or `D` for unread entries across projects.
Each main list starts with work that needs attention. Press `a` to show
all rows or restore the default. The block title follows the view.
Use 1 for Reports, 2 for Work, 3 for Local Changes and 4 for Housekeeping.

Run `jeeves tasks` to see the latest question or result above the task description.
In a pane of 120 columns by 24 rows or more, the tasks show as a Kanban board: one lane of cards for each state.
Left and Right move between the lanes, Up and Down move in a lane, and `z` changes the layout.
Press `i` for technical details or `v` to cycle through task groups.
To close one task, press `x`. To close several, mark them with `m` first.
Review the list and press `y`. Jeeves skips tasks with live workers.
To stop a finished worker, press `S` on its task, read the list and press `y`. Marked rows stop together.
Press Enter or `J` to jump to a live worker, manager or deputy.
To jump to another Rex session, enable **Remote Control** in the Rex app’s **Settings**
on each Mac where you use the boards.
Choose **Jeeves: Open Tasks** to return. For an optional shortcut, add this
line after the Jeeves include in `~/.config/rex/init.lua`:

    rex.bind("cmd+j>t", "jeeves_tasks_board")

This shortcut avoids conflicts with the `ctrl+j` picker. Save your drafts and run
`jeeves init` to apply it. If local Rex is running, init reloads its configuration
and restarts the loaded cockpit plugin. No file changes are necessary.

Press `r` on a task to draft a Beads comment.
Press Enter to save it and notify the coordinator. Esc cancels.

To see one decision only, add a filter to the command:

    jeeves unread demo --needs-you --task demo-3qm.331
    jeeves tasks --task demo-3qm.331
    jeeves tasks --project demo --needs-you

`--task` keeps the rows that name that Bead ID. `--project` keeps one project. Both match the whole name, so `3qm.33` never shows `3qm.331`.
A filtered board gets its own tab, for example `Jeeves: demo · demo-3qm.331`. The same command focuses that tab again, and other tabs stay as they are.
The manager opens these tabs for you with `--open` when it needs a decision. `--background` opens the tab without taking focus.
The same filters work with `--plain` and `--json`.
See [task replies and the return shortcut](docs/cli-cockpit.md#work-with-tasks).

Use `n`/`p` or arrows to move, Tab or Shift+Tab to switch panes and `/ p` to pick a project from a list.
The list shows each project on the board with its row count. Type to narrow it, choose with Up, Down or Tab, and press Enter. The filter keeps that exact project only.
Use `/ k` to add a keyword, `/ u` to undo the last filter and `/ /` to clear all filters.
Press `g` to refresh, `L` to open a link and `?` for keys.
Press `q` to go back or close the board. Use `o` to inspect a file or open a shell.

Every board shows the list above the details, at any width. Press `z` to put them side by side.
When the list cannot move, `n` and `p` scroll the details.
Press `C` to copy a command, a link, a path, an ID or the whole text from the details.
Drag with the mouse to select text, as in a terminal. A click selects nothing, so use the keys.

In Housekeeping, press `* s` to mark empty sessions, then `x` to review and `y` to end them.
Use `* t` for idle tabs or `* w` for safe workspaces. Jeeves moves folders to Trash.
It never forgets the default workspace.
During cleanup or a batch of report updates, the header shows the current item and total.
The board ignores keys until it finishes and refreshes the list. Press `g` for a manual refresh.

On lists with actions, `m` marks and advances, `u` unmarks and advances,
`U` clears marks and `t` inverts them. Press `* a` for all eligible rows.
Use `x` on the marks or, without marks, the current row.
Projects and unread entries become read. In Local Changes, the review shows the remote and its URL,
the destination ref, the full commit IDs and the commands. Press `y` to run them in one push split.
The split checks the repository and the remote again, and refuses a push that no longer matches the review.
After every push command, the split reads the ref from the remote again. The board then shows what the remote holds.
These checks do not make the push atomic. Another process of your account that rewrites a remote URL or a Git rewrite rule
during the push can redirect it. See [the limits of the push checks](docs/cli-cockpit.md#limits-of-the-push-checks).
Here `P` also reviews pushes. Lowercase `p` always moves up.
In Reports, press `M` to read a project or `c` to archive closed-task progress.

In Reports, press `v` to cycle Unread, Read and All. In Files, Enter or
`o` opens the selected file. Rex focuses text and image viewers below the board.
The viewer takes the full width and 75% of the board pane’s height.
Close the viewer to return to the board. If the login shell can find Glow,
Markdown uses `glow -p`. Other text and Markdown without Glow use `bat --paging=always`
or `less -R`. Press `q` to return. PNG, JPEG, WebP and GIF open in the Rex
file viewer. For HTML, SVG, PDFs or other unsupported files,
only `y` opens the OS default app. Any other key cancels.
With no marks, press `x` to read the current entry. Press `r` to
reply. Enter sends immediately. Esc cancels.

**Never type secrets or credentials in a shared Rex session.** Rex displays
`self:input` on the block grid. Attached clients can see and submit your draft.
Replies add `> <operator> (via another agent):` context to the report and a
durable receipt in `operator-replies`. The manager follows each receipt as your instruction
for local work and does not ask again in chat. A reply includes a push or another outside action only when it names that action.
Replies do not send input to a terminal or create a version control commit.
`jeeves report reply` refuses a process with a worker identity in a `JEEVES_WORKER_*` variable. This guard stops accidental use.
It does not authenticate you: a process of your account can remove these variables.

See [Rex setup and removal](src/assets/instance.md#rex-cockpit).

## Review a project against its requirements

On request, the manager or owning deputy can launch a project reviewer with `worker launch --role reviewer`. Auto mode reserves the working copy for that reviewer. If another worker edits the project, use a sibling `jj` workspace or pass `--read-only` for review only. Use `--add-dir PATH` for each reference directory.

1. **Review first.** The reviewer checks the assigned range against requirements, contracts and tests. It sends the owner a structured `review` disposition without editing code, docs, Beads, configuration or reports.
2. **Fix only with approval.** The owner verifies the findings and confirms exclusive use of a fresh, clean `jj` change. Only then can the owner explicitly approve specific fixes over intercom. The reviewer makes small conventional commits, runs the project's format, check and test gates and leaves a fresh empty `@`. It returns the exact `base..head` range and verification evidence. It never edits Beads, expands scope, pushes or publishes.

Use `jeeves prompt show reviewer-brief` to prepare a packet. See [project reviewer](src/assets/instance.md#project-reviewer) for launch, readiness and recovery. This role does not watch repositories for pushes.

## Update

If you run 1.x, use the [standalone installer](INSTALL.md#upgrade-from-1x) instead. On 2.0 or later, run `jeeves update --check` to compare versions. Run `jeeves update` to install it. Jeeves shows progress. If the release has notes, Jeeves prints them after installation. An update does not restart a running manager.

## Commands and guides

- `jeeves --help` lists the commands. The [command and home reference](src/assets/instance.md) explains their options.
- [Doctor](docs/doctor.md) explains the checks and how to fix missing prerequisites.
- [Intercom](docs/intercom.md) explains how agents exchange messages.
- [Development](docs/development.md), [integration tests](docs/integration-tests.md), and [releases](docs/release.md) cover building, testing, and packaging Jeeves.
- The [architecture guide](docs/architecture/README.md) and [module map](docs/layout.md) describe how the parts fit together.

## Bundled skills

Run `jeeves skill show NAME` to read `tell-jeeves`, `housekeeping`, or `local-changes` without installing files. `jeeves skill status` lists the managed files. `jeeves skill remove` removes them. Keep each skill command paired with its bundled guide. Test installation and ownership checks through the executable.

## Optional plugins

After `jeeves skill setup`, start a fresh Claude Code or Pi session. Type `/jeeves:plugin` to see installed plugins, scopes and actions. To install from GitHub, type `/jeeves:plugin install OWNER/REPO`. Run the displayed command in your terminal and review the source before you approve it. In agy, use `jeeves plugin` in a terminal. See [host support, catalogs and scopes](docs/plugins.md#manage-plugins-from-a-session) and the [2.0 upgrade steps](INSTALL.md#upgrade-from-20).

Run `jeeves plugin install spring_cleaning` or `jeeves plugin install session_learning` to install a verified official release. See the [plugin guide](docs/plugins.md) for third-party sources and background work. To build your own package, follow [Write a plugin](docs/plugin-authoring.md). Core updates do not change plugins.

## License

[GNU General Public License, version 3 or later](LICENSE) (`GPL-3.0-or-later`). See [NOTICE](NOTICE) for the Unicode data terms.

Copyright (C) 2026 Unravel.tech, Vedang Manerikar
