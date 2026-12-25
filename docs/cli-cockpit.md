# Daily commands in Rex

Interactive boards require Rex `1.1.0-preview.2` or newer.

Rex is a hard dependency of Jeeves. The rich views live in Rex blocks.
The minimal `--plain` fallback is temporary while the Rex custom-block
APIs are in preview. Use `--json` for automation.

Save drafts before running `jeeves init` or `jeeves update`. Both refresh
the Lua files, reload local Rex configuration and restart the loaded
cockpit plugin. They leave the server and other sessions running.
After a local build or an offline update, wait for Rex to start.
Then run `jeeves init`. Use `jeeves doctor` to check the files. For manual recovery,
run these commands in order. Resolve any reload errors before restarting
the plugin. If the plugin is not loaded, skip the restart.

    rex --autostart=false config reload --json
    rex --autostart=false api call server.plugin_restart '{"name":"org.jeeves.cockpit"}'

Use `jeeves init --dry-run` to preview the steps without contacting Rex.

Init records its plan in `rex-recovery.json` in the state directory before it
writes the first Lua file, and removes the plan after it writes the marker.
If init stops between those steps, run `jeeves init` again. It accepts the
files that the plan names, finishes the update and removes the plan. Until
then `jeeves doctor` and `--dry-run` report the files as `outdated` or
`missing`. A file with other contents is your edit: init reports `modified`
and changes nothing. An unreadable plan also stops init. Inspect the file
before you remove it. Concurrent runs wait on `rex.lock`.

Init writes each file to one stage file in the Rex directory, then renames it
into place. The plan records the exact name of that stage file,
`.stage-` and 32 hex digits, before init creates it. A rerun removes only a
regular file with that exact name. Any other extra file is a conflict, even if
its name looks like a temporary file, and init leaves it as it is. Immediately
before each rename, init reads the file again. If you changed it after init
inspected it, init stops and does not replace it. A directory that an
older Jeeves left without a marker has no plan, so init still reports a
conflict for it.

When stdout is a local terminal, Jeeves checks block_creator.list for
org.jeeves.cockpit on the local host. Rex identifies the caller with
REX_SESSION_ID and REX_BLOCK_ID or REX_SESSION and REX_BLOCK.
With only a pane ID, Jeeves uses `rex block inspect` to find the session.
It never starts Rex or guesses a tab
from another client's focus. Use --plain for text or --json for automation.
If dispatch fails, the command prints its normal text.

An agent's shell has no terminal on stdout, so a board command prints text there.
Add `--open` to open the board anyway. The command prints `Opened` or `Focused` and the tab title.
If the board cannot open, the command fails with the reason and prints no table.
`--background` implies `--open`, sets `focus=false` and skips the focus and selection calls.

Each unfiltered CLI board command opens a new tab. It never reuses an open board.
A filtered command opens a decision tab, as [One decision in one tab](#one-decision-in-one-tab) describes.
Jeeves calls `session.new_window` with `focus=true`, a `window_label` such as
`Jeeves: Projects` and one `org.jeeves.cockpit.board` block. It then calls
`session.focus_block` with the new block ID for keyboard input.
Jeeves also asks the originating app to select the window with `session.select`.
Without a client ID it asks each attached app that supports the action.
Enable Remote Control for app selection. Server focus alone does not control the app.
At the top level, `q` restores the original terminal if its session, tab and pane still match.
It then calls `block.close` on the board. If the board is the
last block, Rex closes the tab. The original shell stays open.

The block receives these options:

    {client_id, session_id, host_id, command, view, project, decisions, needs_you, commits, dedicated, source_session_id, source_window_id, source_block_id, task, entry, target, key}

The first six fields are strings. An empty project means all projects.
The four fields after `project` are booleans. The optional source IDs are strings. Jeeves sets `dedicated` to true.
`task`, `entry`, `target` and `key` are strings. They are empty for an unfiltered board. `target` is the decision tab title.
`key` is the exact target: `command|project|task|entry|needs-you|decisions`, with the whole IDs and an empty field for a flag that is off.
The command determines the view:

| Key | View | Commands |
| --- | --- | --- |
| 1 | Reports | `projects` lists projects. `projects NAME` opens unread entries and decisions for one project. `unread` respects `--decisions`, `--needs-you`, `--task` and `--entry`. |
| 2 | Work | `tasks` and `status` show coordinator health and workers in order of urgency. Press Enter or `J` to jump to a live worker, deputy or manager. |
| 3 | Local Changes | `local-changes` lists local commits and shows recent file statistics. `--commits` puts focus on the details. |
| 4 | Housekeeping | `housekeeping` shows idle tabs, empty sessions and workspace candidates. |

The Rex command palette has three Jeeves actions. **Jeeves: Open Projects**
and **Jeeves: Open Cockpit** both open a new tab on Projects.
**Jeeves: Open Tasks** focuses an open Work board or opens a new Tasks tab.
Use keys 1–4 to switch boards. The cockpit's own `:` menu is separate
from the Rex palette.

The block title follows the view, for example
`Jeeves: Projects` or `Jeeves: demo`. The tab title follows it while the board
is the only block and you keep the default title.
If Rex has not drawn a frame, the board requests a 100 by 24 grid. A connected client supplies its own dimensions.

## One decision in one tab

A filter narrows a board to the rows of one decision:

| Command | Board |
| --- | --- |
| `jeeves unread demo --needs-you --task demo-3qm.331` | Unread entries of `demo` that name the task and need you. |
| `jeeves unread demo --entry ID` | One unread progress update or decision, by the ID from `jeeves note` or `jeeves unread demo --json`. |
| `jeeves note demo --open` | The entry that the command writes from stdin, in the same tab as `unread demo --entry ID`. |
| `jeeves projects demo --task demo-3qm.331` | The same entries as `unread demo --decisions --task demo-3qm.331`. |
| `jeeves tasks --task demo-3qm.331` | Work with the filter `[task: demo-3qm.331]`. It also shows a parked task. |
| `jeeves tasks --project demo --needs-you` | Work with the filter `[project: demo]` and the Needs You group. |

`--task` matches a whole Bead ID. The project prefix is optional on both sides, so `3qm.331` finds `demo-3qm.331`.
`3qm.33` never finds `3qm.331`. `--project` matches the whole `project:NAME` label, so `demo` never finds `demo-tools`.
`--plain` and `--json` apply the same filters. Filtered `tasks --json` prints `tasks` and `workers` in the `overview --json` shape.
On Work, the filters appear in the header. Press `/ u` or `/ /` to widen the view.

A command with `--task` or `--entry`, a `tasks --project` command and an `unread PROJECT --needs-you` command each get a decision tab.
The tab title names the decision, for example `Jeeves: demo · demo-3qm.331`, `Jeeves: Tasks · demo-3qm.331` or `Jeeves: demo · needs you`.

`--entry` selects one entry, so each entry gets its own tab. Jeeves finds the entry before the tab opens.
It looks in `progress.md` and `decisions.md` of the project, or of all projects when the command names none. `--decisions` is not needed.
The title has the project, the kind and the first eight characters of the ID: `Jeeves: demo · progress 0123abcd` or `Jeeves: demo · decision 89abcdef`.
The header of the board shows `One progress update` or `One decision`. The row is selected, so `r` and Enter send a reply at once.
If no unread entry has the ID, `--open` fails with a reason and opens no tab. On a terminal the command prints the same reason.

Before it opens a tab, Jeeves asks each board in the session for its `summary`. A board answers with its `target` and its `key` while it still shows that launch.
Jeeves reuses a tab only when the key equals the key of the new command. The title does not decide.
Two entries whose IDs start with the same eight characters have the same title and two tabs.
The same holds for `unread demo --task ID` with and without `--needs-you` or `--decisions`.
For an equal key, Jeeves calls the board's `show` method with the new options and focuses that tab.
A board that holds a reply draft refuses `show` and keeps the draft. Jeeves then asks for the summary again.
If the key is still equal, Jeeves focuses that tab. If it is not, or the board does not answer, Jeeves opens a new tab.
Other decision tabs and the general boards never match, so they stay as they are. A board that you moved to another view no longer matches, and Jeeves opens a new tab.

A manager or deputy opens a decision tab from its tool shell with `--open`:

    jeeves unread demo --needs-you --task demo-3qm.331 --open
    jeeves tasks --task demo-3qm.331 --open
    printf '%s\n' 'NEEDS YOU: choose a port for demo-3qm.331.' | jeeves note demo --decision --open
    jeeves unread demo --entry 89abcdef... --open

`note` prints `Added to projects/demo/decisions.md` and `Entry ID: <id>`. `note --json` prints the same facts as JSON.
`note --open` then prints `Opened` and the tab title. If the tab cannot open, the entry stays saved.
The error then gives the `unread --entry` command, so the manager does not write the entry twice.

For several decisions, it runs one command for each decision and adds `--background` to all but one.
Workers and reviewers never open boards. They send the question to their coordinator.

## Work with tasks

Run `jeeves tasks`. Use `n` and `p` to select a row. The lower pane shows
the next action, latest update and description. Press `i` for launch records,
worker locations and comment history. Press `v` to cycle through All Active,
Needs You, Running and In Review.
Use Tab to scroll through details, `L` to open a link, and `C` to copy a command, a link or the text.

To resolve the current task, press `x`. For several tasks, mark them first with `m`.
Review the list and press `y` once. Jeeves skips live or unconfirmed workers.
The local operator can close tasks for the manager or a deputy.
The board runs `jeeves tasks close ID --if-revision HASH --json` for each task.

### Stop a worker, then close its task

A worker that finished its task keeps its tab and its launch receipt until someone stops it.
Jeeves does not close a task while its worker is live. Stop the worker first.

1. Select the task row and press `S`. For several tasks, mark each row with `m` first, then press `S`.
2. Read the sheet. It lists each worker with its task ID and task status, for example `atlas-review · demo-12 · needs review`.
   The first line counts the workers and the marked rows that have no worker.
   A line that starts with `Skipped` names a worker that the board refuses to stop, with the reason.
3. Press `y` to stop the listed workers. Any other key cancels.
4. Press `x`, then `y`, to close the tasks. The marks stay after the stop, so `x` acts on the same rows.

If you press `y` in step 3, a worker with the status `working` loses its unfinished turn. Read the status column first.

For each worker, the board runs `jeeves worker stop NAME` with four flags and `--json`.
The flags are `--expect-task`, `--expect-generation`, `--expect-agent-session` and `--expect-block`.
They hold the task, generation, agent session and pane of the worker that the sheet showed.
The command ends the agent process, closes its tab and removes its receipt. The task stays open. The header shows `Working 2/5: Stopping NAME`
and the board repaints between workers. One stop can wait up to 30 seconds for the agent to exit.

The board refuses a worker in each of these cases:

- Jeeves cannot find the tab of the worker on this Rex host.
- Another Rex host or another terminal runs the worker.
- The worker is dormant, resuming or not yet confirmed.

`jeeves worker stop` then checks the receipt, the pane and the process again, and refuses a worker that changed.
A worker name can get a new worker after you read the sheet, for example through `jeeves worker resume` or a new launch.
`jeeves worker stop` holds the worker lock and compares each flag with the receipt before it sends a signal.
If one value differs, it stops nothing and reports, for example,
`worker atlas-review changed after it was confirmed (generation is now 3, not 2); nothing stopped`.
The board then refreshes. Read the row again before you press `S`.
If a row does not carry all four values, the sheet shows `Skipped ...: worker identity incomplete, refresh with g`.
For a receipt that never recorded an agent session, run `jeeves worker stop NAME` in a shell.
Without the flags, the command stops the worker that the receipt names at that moment.
The footer shows the result, for example `Stopped 3 of 4 workers: atlas-review: worker foreground changed; refusing signal`.
Select a failed row to read its reason under `Stop failed`. The board refreshes after the last worker.
`S` never stops the manager or a deputy. Use `jeeves stop` for the manager.
It checks the task and owner against `jeeves tasks detail ID --json` before closing.
Beads enforces its close policy. After closure, Jeeves removes `jeeves:needs-you`
and `jeeves:needs-review`. Other labels stay in place.
If a task changes, press `g` and review it again before retrying.

Press Enter or `J` to jump to the selected agent.
To jump to another Rex session, enable **Remote Control** in the Rex app’s **Settings**
on each Mac where you use the boards.
Jeeves checks the live agent and its Rex location again.
If the pane moved or closed, press `g` and select again.

To return from any tab or session, choose **Jeeves: Open Tasks**.
Rex looks for a Tasks board in the current session first, then in other sessions.
If none is open, Rex opens a new `Jeeves: Tasks` tab.
For a shortcut, add this line after the Jeeves include in `~/.config/rex/init.lua`:

    rex.bind("cmd+j>t", "jeeves_tasks_board")

This shortcut avoids conflicts with the `ctrl+j` picker. Save your drafts and run
`jeeves init` to apply it. If local Rex is running, init reloads its configuration
and restarts the loaded cockpit plugin. No file changes are necessary.

For a shortcut or palette action, Rex returns `session.select` directly to the app that called it.
For jumps from inside a board, Jeeves uses `client.perform` to request `session.select`.
If Rex identifies the invoking app, Jeeves switches only that app.
Otherwise, the jump switches all attached apps that support session selection
and allow Remote Control. If a jump fails, read the footer and press `g` to refresh.
Within a session, `session.focus_block` also selects the containing window.

On a task, press `r` to draft a reply. Never enter secrets in a shared session.
Press Enter to send immediately. Esc or a blank reply cancels.
Jeeves checks the task and its owner again before it posts a local Beads comment.
If either changed, press `g` to reload. Check the task, then press `r` to reopen your draft.
The coordinator gets a `task-reply` event and follows the reply as your instruction. It relays what the worker needs.
For local work, the coordinator acts at once and does not ask you again in chat. Local work is task changes, local file edits or removals, closing tasks, stopping workers and follow-up tasks.
A reply includes a push, a pull request, a public comment, an email, a deployment, a publication, credential use or a payment only when it names that action.
The coordinator never edits guard or permission policy. Only you change policy.
The reply itself changes no labels or status.
If the comment was saved but the wake failed, contact the coordinator instead of posting again.

## Move around the board

The CLI and palette use the same controls. The header shows the current
row and scope. Wider headers also show focus and refresh time.
The list sits above the details. Both use the full width. The divider
names the pane that responds to movement keys. A short list leaves more
space for details. Below five rows, only the focused pane appears.
On a grid of 72 by 12 cells or more, the board uses the layout in
[Read the board at a glance](#read-the-board-at-a-glance).

| Key | Action |
| --- | --- |
| `n`, `j`, Down / `p`, `k`, Up | Next / previous row. In the details, and on a list that cannot move, next / previous detail line. |
| `<` / `>` or `G` | First / last |
| Space, PageDown / `b`, PageUp | Next / previous page |
| `L` | Open a link in the selected entry. For multiple links, use Up or Down, then Enter. Esc cancels. |
| `C` | Copy from the details of the selected entry. See [Copy from the details](#copy-from-the-details). |
| Tab or Shift+Tab | Switch between the list and details. Up and Down move in that pane. |
| Enter | Open a project, report or file. Jump to an agent. On other rows, switch panes. |
| `l`, Right / `h`, Left, Backspace | Enter a project, report or detail / go back |
| `l`, Right / `h`, Left on the Kanban board | Select a card in the next / previous lane. Tab moves focus to the details. |
| `/ p` | Pick a project. Type to narrow the list, choose with Up, Down or Tab, then press Enter. |
| `/ k` or `/ n` | Add a keyword to the current filters. Enter applies it. |
| `/ Backspace` or `/ u` | Remove the last filter. |
| `/ /` | Clear all filters. |
| `a` | Show all rows on a main list. Press again to restore the default. |
| `f` | Open Files for the selected project. |
| `g` or `R` | Refresh. If the row still exists, keep it selected. On tasks and report entries, `r` starts a reply. |
| `?` | Show keys for the current view. Close with `?`, `q` or Esc. |
| `q` | Back one level. At the root, close only the board. |

The header shows how many rows are visible out of the inventory. Work
shows requests for you, reviews, ongoing work and ready tasks, in that
order. Use `a` to include idle, deferred and closed work. Of the closed
tasks, the board holds the 50 that closed last. Local Changes
starts with unpushed repositories, most commits first. Housekeeping puts
safe actions before blocked workspaces. Use `a` to inspect retained
workspaces, busy tabs or clean repositories in their respective views.

In a text field, letters are literal. Esc cancels input. After a failed save,
`q` or Esc asks whether to discard the draft. Press `y` to discard or `n` to keep it.

## Scroll the details

Tab moves focus to the details. There, `n`, `j` and Down scroll down, and `p`, `k` and Up scroll up.
Space, PageDown, `b`, PageUp, `<` and `>` scroll by a page or to an end.

The same keys scroll the details from the list when the list cannot move in that direction.
A board with one row, such as a decision board, then scrolls with no change of focus.
On a longer list, `n` on the last row scrolls the details of that row, and `p` selects the previous row.

## Copy from the details

Press `C` on any board to copy from the details of the selected entry. The key works from the list and from the details.
The Copy sheet lists each choice with a number:

| Choice | Source |
| --- | --- |
| `command` | Code of several words, such as `jeeves read demo --all`, and the push command of a repository. The copied jj push command has no `--at-op=CHECKED` option, so that it runs as pasted. |
| `code` | Other code spans and code blocks. A block keeps its lines and its relative indent. |
| `link` | Each link in the entry |
| `path`, `commit`, `ID` | The fields of the row: a repository or workspace path, a local commit, a task or tab ID |
| `details` | The whole text of the entry, with its Markdown marks. It is always the last choice. |

In the sheet, press a digit from `1` to `9` to copy that choice. Use `n` and `p` or Up and Down to choose, then Enter.
Press `C` again to copy the whole text. Esc or `q` closes the sheet with no copy.
An entry with only its text has no sheet. `C` copies the text at once.
The footer then shows a notice such as `Copied command to clipboard.`

The board hands the text to Rex with the clipboard call of the block. Rex records a clipboard write for that block,
as it does when a terminal program copies with OSC 52 (the escape sequence that sets the clipboard).
A Rex app applies such a write on the machine that shows the board, not on the machine that runs the server.
No shell and no `pbcopy` process sees the text. Control characters never reach the clipboard.
The tests read the copy back from a private Rex server with no app. They do not prove the paste in a Rex app.

You can also drag with the mouse to select text on the board, as in a terminal. The board asks Rex for no mouse
events. A block that asks for them gets every drag, and Rex preview.2 then starts no text selection for the whole
life of the block. For this reason a click does not select a tab, a row or a pane. Use the keys.
The tests show on a private Rex server that mouse tracking is off. They do not prove the selection in a Rex app.

## Filter by project, then by keyword

Press `/` to see the filter keys. Esc cancels the prefix or the current edit.
Press `/ p` to open the project list. It shows each project on the board with its row count.
Type to narrow the list. A name that starts with your text comes first. Up, Down, Tab and Shift+Tab move the choice.
Enter applies the chosen project. Esc closes the list and changes nothing.
For example, press `/ p`, type `demo`, then press Enter. Press `/ k`, type
`fix`, then press Enter. If two of twelve rows match both filters, the header shows
`2/12 [project: demo] [keyword: fix]`.
Press `g` to refresh without losing the filters. Add another keyword to narrow the list again.

A project filter keeps the whole name only: `demo` never keeps `demo-tools`.
A second `/ p` replaces the project and keeps the keywords. The list counts rows under those keywords.
On Local Changes and workspace rows, the project is the repository name without the `.root` suffix.
For tabs and sessions in Housekeeping, it is the session name.
On a wide board, the list opens as a sheet over the board. You can also press `:` or Ctrl+K and choose `Filter project: demo`.
A smaller grid shows the same list as plain rows.

## Read the board at a glance

On a grid of 72 columns by 12 rows or more, the board adds a tab bar, color and two panes.
A smaller grid keeps the plain layout. Use the same filter keys without the command palette.

- The tab bar shows the four boards. A badge counts the rows that wait: reports that need you,
  tasks that need you, repositories with local commits, and safe cleanup actions.
  The right end shows `live` with the refresh time, `syncing` during a load, or `STALE`.
- The colors follow the theme of the Rex app. Each color has a light value and a dark value,
  and body text uses the text color of the theme. You set nothing.
- On Work, a row of cards shows the manager, the running deputies and five counts: needs you,
  failed, suspect, working and in review. A bar at the left edge of each card has the color of
  its state. Each card draws its last 24 refreshes as a small graph. A refresh with a count of
  zero is a faint line.
  Chips show the row count of each `v` group.
- A colored pill gives the state of each row. A pulsing dot marks a running agent.
- The details of a Work row start with the project and the task name. The next line shows the
  state, the task ID, the worker, the queue rank and the minutes since progress. The key hints
  follow, with each key in the key color.
- At 101 by 17 cells or more, the comparison column shows the queue rank and the minutes since
  progress, the unread reports, the unpushed commits or the cleanup status. The badge has the
  color of the state. The bars grow in after each refresh.
- At 120 by 24 cells or more, Work opens as the Kanban board, with the details below it.
  You set nothing. A smaller pane shows Work as a list.
- On every board, the list sits above the details at any width. The details take the full width of the pane,
  so a mouse drag over them selects no text of the list. Press `z` to put the list and the details side by side.
  A scrollbar appears when a pane holds more lines than it shows.
- A notice appears as a highlighted bar on the last row.
- A new home has no project and no task. Reports then shows `No projects yet. Reports appear here when the manager starts work.`
  Work shows `No tasks yet. File one with jeeves intake, or ask the manager.`

| Key | Action |
| --- | --- |
| `:` or Ctrl+K | Open the command palette. Type a few letters of a command or a row. Up and Down choose. Enter runs. Esc closes. |
| `z` | Cycle the layout: auto, board, side by side, stacked. Each press changes the frame. |

The command palette lists the commands of the current board and shows the key of each one.
It matches letters in order, so `gowo` finds `Go to Work`. With a query, it also lists the rows
of the board, and Enter selects that row. A command runs the same key that you can press yourself,
so each confirmation and each stale-data check still applies.
The palette and the project list float over the middle of the board. The board behind them turns faint.
The `?` sheet shows each key in the key color.

The Kanban board shows Work as lanes of cards: needs you, attention, in review, working and queue.
A lane with no cards does not show. Each card is a filled block of two rows with a bar in the color of its lane.
Auto is the default layout. It shows the Kanban board when the Work pane has 120 columns and 24 rows or more.
On a smaller pane, and on every other board, auto shows the list above the details.

On the Kanban board, Right and `l` select a card in the next lane that has cards. Left and `h` select one in the previous lane.
The selection keeps its row in the lane. If the lane is shorter, the last card of the lane is selected.
At the first lane and at the last lane, the selection stays where it is. These keys never move focus to the details.
Next and previous move down a lane and then into the next lane. The details stay below the board.
Tab and Shift+Tab move focus to the details and back. In the details, Left and Backspace return to the board.
To go back one level from the board, press `q`, Esc or Backspace.

`z` skips a layout that draws the same frame as the current one. On a wide Work pane, it shows the list beside
the details, then the list above the details, then the Kanban board again. On a smaller Work pane, `z` shows
the Kanban board, then the list beside the details, then auto again. On the other boards, `z` switches between
auto, with the list above the details, and side by side.

Motion needs no setting. The board redraws on a timer only during a load, for half a second
after a selection or a notice, and for the pulse of a running agent.

To try the cockpit of a source checkout without your Rex configuration or Jeeves home, run
`scripts/rex-lab/live.py`. It starts a private Rex server in a temporary directory, loads the
cockpit Lua files of the checkout, and answers with synthetic data. Ctrl+C ends it and removes the directory.
To print one frame of a decision board, pass the block options as JSON:

    scripts/rex-lab/live.py shot --summary --launch '{"command":"tasks","task":"lab-101","target":"Jeeves: Tasks · lab-101"}'

To see what a copy puts on the clipboard, add `--clipboard`. The last line is JSON with the text that the private
server holds, and with `mouse_tracking`, which is false while a drag can select text:

    scripts/rex-lab/live.py shot --view local-changes --keys 'j C 1' --clipboard

To see one report entry in its own tab, take a lab entry ID and pass it as `entry`:

    ID=$(scripts/rex-lab/fake_jeeves.py unread harbor --decisions | python3 -c 'import json,sys; print(json.load(sys.stdin)["entries"][0]["id"])')
    scripts/rex-lab/live.py shot --view reports --launch '{"command":"unread","project":"harbor","decisions":true,"entry":"'$ID'","target":"Jeeves: harbor · progress '${ID:0:8}'"}'

Add `--keys 'r o k <enter>'` to send the reply `ok` and see the confirmation. Add `--keys 'x'` to mark the entry read without a reply.
The lab keeps both changes in its own state file, so the entry leaves the Unread lists as it does in a Jeeves home.
`make test` runs these two captures when `rex` and `lua` are on PATH.

To move between the lanes of the Kanban board, send arrow keys to a wide Work pane:

    scripts/rex-lab/live.py shot --view work --size 150x34 --summary --keys '<right> <down> <right> <tab>'

`--keys` also accepts `<left>`, `<up>` and `<shift+tab>`. `make test` runs captures of the default layout, the lane keys, Tab and `z`.
The lab sends each arrow key with the text of its terminal sequence. A Rex server with no app drops an arrow key that has no text.

A Rex server without an app draws the dark value of each color. To see the light values, fix the theme of one capture.
The HTML format writes a page with the background of that theme:

    scripts/rex-lab/live.py shot --view work --size 150x34 --theme light --format html > /tmp/cockpit-light.html
    scripts/rex-lab/live.py shot --view work --size 150x34 --theme dark --format html > /tmp/cockpit-dark.html

`scripts/rex-lab/live.py check` runs `rex config check` on the lab configuration.
It then makes sure that the private server loads the cockpit plugin.

The lab Housekeeping board has three forgotten folders and one landed workspace.
The lab Trash refuses `harbor.v3-locked` one time. To see a marked cleanup fail for one row and succeed on the second attempt, run:

    scripts/rex-lab/live.py shot --view housekeeping --size 200x16 --settle 0.3 --keys '* w x <wait:1> y <wait:4>'
    scripts/rex-lab/live.py shot --view housekeeping --size 200x16 --keys '* w x <wait:1> y <wait:4> x <wait:1> y <wait:3>'

## Mark rows and execute

In Housekeeping, press `* s`, then `x`. Review the empty sessions and press `y` to end them.
Repeat with `* t` for idle tabs or `* w` for safe workspaces.
To choose individual rows, press `m` instead. A star appears beside each mark.
The header shows the total.

| Key | Action |
| --- | --- |
| `m` / `u` | Mark / unmark and move down. A protected row stays unmarked and shows the reason. |
| `U` or `* !` | Clear all marks. |
| `t` | Invert marks on eligible rows in the filtered list. |
| `* a` | Mark all eligible rows in the filtered list. Esc or `q` cancels the prefix. |
| `x` | Execute on marked rows. With no marks, use the current row. |
| `S` | On Work only: stop the workers of the marked rows. With no marks, use the current row. The marks stay. |

Projects with unread reports, unread entries and repositories with unpushed commits support marks.
A push requires a remote, a successful inventory and a push plan. Files has no bulk action.
Changing the filter or refreshing removes marks on rows that disappear or lose eligibility.
Opening a child view keeps the parent selection.

For a batch, project, push or cleanup, review the counts and targets.
Use Down or PageDown to see the rest. At the end, press `y` to confirm.
Press `n` or Esc to cancel without losing marks.
Jeeves runs cleanup and report actions one at a time, then refreshes the list.
It clears successful marks and reports failures and skips.
A failed cleanup keeps its mark. The status line names the first row that failed and gives the reason.
If more rows failed, select each marked row. Its details show the reason under `Last attempt failed`.

## Read reports and open files

The lower pane highlights Markdown headings, emphasis, code, quotes and
status markers. Underlined links work with `L` from either pane.
Jeeves uses `rex open` for HTTP and HTTPS. A local `file:///` link opens
the live server file with the same viewers as Files. Links in code
examples are not actions. Rex preview.2 does not document a clickable
link attribute for custom board cells. Use the keyboard to open links.

Press `1` for projects. Projects that need you come first, followed by
other projects with unread reports. Only unread report entries count.
Beads tasks appear in Work. Press `a` to include
quiet projects. Enter opens the same Reports view as `jeeves projects NAME`.
It starts with unread progress and decisions, with requests for you first.
Press `v` to cycle through Unread, Read and All. Use `a` for Unread or All.
Press `o` for a project shell or `f` for Files. Use `i` for the project list.
Press `M` to mark all unread progress and decisions in the selected
project Read. For multiple entries, press `y` to proceed.
Press `c` to archive closed-task progress across projects.

The CLI equivalent is `jeeves read PROJECT --all`. Omit `--all` for
progress only, or use `--decisions` for decisions only.
Use `jeeves read --closed --dry-run` to preview cleanup. Add
`--project PROJECT` to limit the scan. Remove `--dry-run` to apply it.
An entry must name at least one known task, and all referenced tasks
must be closed. Use full IDs or unique short IDs. Ambiguous IDs keep
the entry unread.

Press `D` for unread entries and decisions. On Projects, `x` reads all reports for each selected project.
On Reports and Unread, `x` moves a single unread entry to Log immediately.
For multiple entries, confirm once. Each move checks the file revision and updates `projects/INDEX.md`.
If a write fails, Jeeves skips later entries in that file. Press `g` and review before retrying.
Press `r` to reply. Enter sends immediately. Esc or a blank reply cancels.
A reply to an unread entry also marks it read. In one update, Jeeves appends the reply, moves the entry and the reply to the top of Log,
lowers the count in `projects/INDEX.md` and saves the reply receipt for the manager.
The board says `Reply saved and marked read. Manager review pending.` and the entry leaves the Unread list.
The receipt is saved, not delivered. The manager reads it at its next `report pending` check.
The manager then follows the reply as your instruction, under the same rules as a task reply, and acknowledges the receipt with `jeeves report ack`.
A tab that shows one entry then shows `Reply saved and marked read. Press q to close this tab.`
A reply to an entry in Log moves nothing, and the board says `Reply saved. Manager review pending.`
If the entry changed, press `g` to reload. Check the entry, then press `r` to reopen your draft.
Attached clients can see and submit drafts. Never type secrets.
`jeeves report reply` refuses a process that has a worker identity in a `JEEVES_WORKER_*` variable.
This guard stops a worker that runs the command by mistake. It does not authenticate you.
A process of your user account can remove these variables and record a reply.

Press `f` on a project or in Reports to browse Files. Press `q` to return
to the list you came from. In Work, `v` cycles task groups. Use `w` to
select a linked worker and `o` for worker evidence.

In Files, Enter or `o` opens a revision-checked copy. For both Files and file links (`L`), Rex focuses the viewer below the board.
The viewer takes the full width and 75% of the board pane’s height.
Close the viewer to return to the board.

The text viewer looks for tools
on the terminal login shell's PATH, not the plugin's PATH. If it finds Glow,
Markdown uses `glow -p`. Other text, including code, logs and JSON,
and Markdown without Glow use `bat --paging=always`. Without Bat,
Jeeves uses `less -R`. The focused split shows the filename.
Press `q` to close it. Press `B` on a file to browse its export directory.

PNG, JPEG, WebP and GIF files open in the built-in Rex file viewer.
The client can show file information instead of pixels. Rex does not
promise to render SVG. For SVG, HTML, PDFs, Word documents and other
binary files, the board asks before opening the OS
default app. Only `y` runs `rex open` to send the copy to the connected
client. Any other key cancels. If Rex or a client is absent,
Jeeves tries local `open` or `xdg-open` after you press `y`.

## View a file from a terminal

The file picker has no Rex palette entry. Check the client shortcuts and
`rex keymap` first. If the sequence is free, add this line after the Jeeves
include in `init.lua`. If you used `jeeves_view_file`, replace that binding:

    rex.bind("ctrl+j>f", "jeeves_cockpit", {view_file=true})

In a terminal, press Ctrl+J then F. Pick a visible server path or file URI,
newest first. If none match, type a path. Relative paths use the terminal's
reported directory. Check the full path before you choose. The picker opens
a focused tab for text and raster images. It does not change what a mouse
click does.

The action reads up to 64 KiB from the active grid, not scrollback.
It checks at most 64 distinct candidates and ignores hidden link targets.
Use a regular file, not a symbolic link. Unlike Files, this action reads
the live path, not a revision-checked copy. Only open files you trust.
For an external app, type `y` at the prompt. Cancel to keep the file on
the server.

## Review actions

In Local Changes, `p` moves to the previous row. Press `o` to open a
focused terminal split in the selected repository without pushing.
For example, use that shell to push a specific bookmark instead of the tip.

`jeeves local-changes --json` plans the push of each repository in its `push` object.
The details show the plan, or the reason why the board cannot push.
A plan names the whole scope of one push:

| Field | Meaning |
|---|---|
| `remote`, `url` | The remote name and its one URL. |
| `bookmark`, `ref` | The local bookmark or branch, and the ref on the remote, for example `refs/heads/main`. |
| `commit` | The full ID of the newest commit to push. |
| `local_commit` | The commit of the local bookmark or branch now. |
| `remote_commit` | The commit of the remote ref, as the repository saw it last. |
| `head` | The revision that must still be `commit`: `@-`, `HEAD`, or empty. |
| `move`, `count` | Whether the bookmark moves to `commit` first, and the number of commits to push. |

The push sends the commits after `remote_commit`, up to `commit`. Both IDs are fixed, so the set of commits is fixed.

For a jj repository, the plan uses the nearest bookmark on or behind `@-`.
The remote is the only one, or `origin` if there are several.
If `@` is empty and has no description, the plan moves the bookmark to `@-` and pushes it:

    jj bookmark set main -r 0a1b2c3d && jj --at-op=CHECKED git push --remote origin --bookmark main

`CHECKED` is the ID of the jj operation that the split checked last. An operation is one recorded state of the repository.
`jj --at-op` makes the push read the bookmark and the expected remote ref from that state, and from no later one.
The review shows this text. `C` copies the command without `--at-op=CHECKED`, because a pasted command has no checked operation.
A pasted push reads the repository as it is then, without the checks of the split.

If `@` holds unfinished work, the board pushes a bookmark that is already ahead of the remote
and does not move it. A jj repository runs jj commands only, in the plan and in the split.
Git commands run only in a repository that has no `.jj` directory.

For a Git repository, the plan pushes the current branch to its upstream branch, and only there.
The command names the URL of the remote, the commit and the ref:

    git push --no-follow-tags --recurse-submodules=no --force-with-lease=refs/heads/main:1f2e3d4c -- /srv/git/atlas.git 0a1b2c3d:refs/heads/main

The push and the reads of the remote ref use the reviewed URL itself, not the remote name.
A change of the remote name after the last check cannot send the push to another repository.
A Git rewrite rule that appears after the last check can. See [the limits](#limits-of-the-push-checks).
Git configuration such as `push.default`, `pushRemote` or `push.followTags` cannot add a branch, a tag or a remote.
The lease is not a force. It makes the remote accept the push only if its ref is still at the reviewed commit.
The pushed commit contains that commit, so the push can only move the ref forward.

The board refuses a repository in each of these cases. `P`, `x` and `m` then show the reason.

- There is no remote, or several remotes and none is named `origin`.
- A Git remote has no push URL, or more than one. A jj remote has a separate push URL.
- A `url.*.insteadOf` or `url.*.pushInsteadOf` rule of Git matches the push URL of a Git remote.
  Git applies such a rule to a URL on the command line, so the push can reach another repository.
  The board does not make this check in a jj repository. See [the limits](#limits-of-the-push-checks).
- No bookmark is on or behind `@-`, or several bookmarks are equally near.
- The nearest bookmark is not tracked on the remote, is in conflict, or diverged from the remote.
- `@` holds unfinished work and no bookmark is ahead of the remote.
- The commits are on other heads, for example in another workspace.
- A Git checkout is not on a branch, the branch has no upstream, or the branch diverged from its upstream.

Press `x` or `P` to review the push. For each repository, the review shows the path, the remote name and URL,
the destination ref, the full ID of the commit to push, the commit of the local bookmark or branch,
the commit of the remote ref, and the commands. If the review is longer than the pane, scroll to its end.
Press `y` to run the pushes in order in one focused split. The split shows each command and its output.

Before the split moves a bookmark or pushes, it reads the repository and the remote again. It refuses the repository if:

- the remote name no longer has the reviewed URL, or a Git rewrite rule now matches that URL,
- the bookmark or branch is not at the reviewed commit, or the upstream of a Git branch changed,
- `@-` or `HEAD` is no longer the commit to push,
- the remote ref is not at the reviewed commit.

Git reads the remote ref from the URL with `git ls-remote`. jj can read a remote ref only with a fetch.
After the local checks pass, the split runs `jj git fetch --remote origin --branch main` for the one bookmark.
The fetch pushes nothing. If the remote moved, the fetch brings that state into the repository, as a fetch by hand does.
A fetch can also change the local bookmark. If the bookmark was at the old commit of the remote ref, jj moves it forward
to the new commit. If the two diverged, the bookmark is in conflict. The split and the board then say that a fetch changed the bookmark.

After a refusal, nothing is pushed and the split moved no bookmark.
The split never moves a bookmark back, and never pushes a commit that the review did not show.
Press `g` to plan again. If the remote already holds the commit, the split runs no push for that repository.

The exit status of a push command is not the outcome of the push.
A remote can accept a push, and the answer can get lost on the way back. The command then ends with an error.
So after every push command, with any exit status, the split reads the ref from the remote again, in the same way.
The remote decides the result. The split does not push again and does not undo a push.

In a jj repository, the split pins one operation after the bookmark move. It makes sure that, in that operation,
the bookmark is at the commit to push and the remote ref is at the reviewed commit. Then it pushes with `jj --at-op`.
If another process moves the bookmark after that, the push still sends the reviewed commit.
jj records the push next to the other operation and merges the two at the next jj command.

The checks have limits. See [Limits of the push checks](#limits-of-the-push-checks).

The split then reports to the board with the `rex` command. Each split has an operation number.
The board accepts one report, and only with the number of its newest split.
A report from an earlier split, or a second copy of a report, changes nothing.
The board shows one of these results:

| Result | Meaning |
|---|---|
| `Pushed 1 commit to main@origin in atlas.root. refs/heads/main on origin holds 0a1b2c3d.` | The push ran and the remote holds the commit. Rex closes the split. |
| `Nothing pushed in NAME: refs/heads/main on origin already holds 0a1b2c3d.` | The remote already held the commit. No push ran. In a Git repository, fetch to update the local view. |
| `Push refused in NAME: the repository or the remote changed after the review. Nothing pushed there.` | A check failed before any push command. |
| `Push failed in NAME (exit 1) before the push command ran. Nothing pushed there.` | A fetch or a bookmark move failed. No push command ran. |
| `Not pushed in NAME (exit 1): refs/heads/main on origin is still at 1f2e3d4c. The remote did not change.` | The push command ran. The remote itself shows that its ref did not change. |
| `Push landed in NAME: the push command failed (exit 1), but refs/heads/main on origin holds 0a1b2c3d.` | The push command ended with an error, but the remote holds the commit. Do not push again. |
| `Push not verified in NAME (exit 0): refs/heads/main on origin holds neither 0a1b2c3d nor the reviewed 1f2e3d4c.` | The remote ref is at another commit. Read the split and inspect the remote. |
| `Push outcome unknown in NAME (exit 1): the split cannot read refs/heads/main on origin. Inspect the remote before you retry.` | The push command ran, and the split cannot read the remote. The push is possibly there. |

Two more sentences can follow a result that is not a success. They describe changes in the local repository, which stay:

- `Bookmark main moved to 0a1b2c3d there and stays.` The split moved the bookmark before the push. The next plan pushes it without a move.
- `A fetch changed bookmark main there.` A fetch of the split moved the bookmark or left it in conflict.

For several repositories, the board counts the pushes and the repositories that were already current.
At the first refusal or failure, the split stops, shows the reason and opens your login shell there.
Exit the shell to close the split.
The board refreshes after the report. If `rex` is not on the PATH of the login shell,
no report arrives. Press `g` after the split finishes to see what remains.

Housekeeping lists safe actions first. Select an idle tab, an empty session
or a workspace. The details show what Jeeves can do or why it will not act.
Press `o` to open a focused shell in the workspace. This also works for
workspaces with edits or active workers. For a missing folder, `o` opens the repository.
Active tabs, the board itself, dirty workspaces and unlanded work stay protected.

Press `x` to review the action and full target. Press `y` to proceed or
`n` to cancel. For a landed workspace, Jeeves runs
`jj workspace forget` before moving the folder to `~/.Trash`. For a forgotten
folder (shown as dangling), it only moves the folder.
For a verified missing sibling, it only forgets the registration.
It never forgets `default` or treats an unknown path as proof of absence. The CLI checks the registration again.
If the status changed, refresh and review the new action. After cleanup the
board reloads. To recover files, look in Trash. Restoring the folder does
not restore its jj registration.
The move needs no Full Disk Access on macOS. Jeeves never lists `~/.Trash`.
If the move fails, the message names the folder and the cause, and the folder stays in place.
Only use a session where you trust all connected clients.

The board reads schema 1 of `overview`, `local-changes`, its diff,
`housekeeping`, and the action receipts. Overview reports the manager's
live terminal status and counts distinct deputies assigned to epics.
An unavailable terminal check means unknown, not offline.

## Limits of the push checks

This section is about the pushes from Local Changes.
The checks find a change between the review and the push. They do not make the push atomic.
Another process of your own user account can change the Git configuration while the split runs.
Jeeves does not protect a push against such a process. Three limits remain.

1. In a jj repository, the URL is not fixed. `jj --at-op` fixes the commit to push and the lease on the remote ref.
   jj 0.44.0 has no option that fixes the URL of a remote for one push.
   `--remote` accepts only the name of a remote, and no `--config` key holds a URL.
   jj starts `git push` with the remote name, and Git reads the URL from its configuration at that moment.
   The split reads the URL immediately before and after the push.
   If a process changes the URL in between, the push goes to the other repository.
   That repository takes the push only if its ref is at the reviewed remote commit, because of the lease.
   If the URL is still different after the push, the board reports `Push outcome unknown`.
   This check finds the change after the push. It does not prevent the push.
   If the process restores the URL before the second read, the split does not see the change.
2. In a jj repository, the split does not read the `url.*.insteadOf` and `url.*.pushInsteadOf` rules of Git.
   It runs jj commands only, and jj 0.44.0 has no command that lists these rules.
   Git applies them to the push that jj starts. `jj git remote list` shows a URL after an `insteadOf` rule,
   so the review shows the real destination. It does not show the effect of a `pushInsteadOf` rule.
   With such a rule, the push goes to the rewritten URL, and the review and the result show the remote URL.
   The split reads the ref from the remote URL after the push, not from the repository that took the push.
   If you use `pushInsteadOf` rules, press `o` and push that repository by hand.
3. In a Git repository, the split reads the rewrite rules before it runs `git push`.
   If a process adds a matching rule after that read, Git applies the rule and the split does not see it.
