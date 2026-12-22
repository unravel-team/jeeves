# Daily commands in Rex

When stdout is a local terminal, Jeeves checks block_creator.list for
org.jeeves.cockpit on the local host. Rex identifies the caller with
REX_SESSION_ID and REX_BLOCK_ID or REX_SESSION and REX_BLOCK.
With only a pane ID, Jeeves uses whoami or session.view to find the session.
It never starts Rex or guesses a tab
from another client's focus. Use --plain for text or --json for automation.
If dispatch fails, the command prints its normal text.

The CLI calls session.new_split horizontally after the caller with focus,
layout.block.flavor = org.jeeves.cockpit.board and layout.block.options:

    {session_id, host_id, command, view, project, decisions, needs_you, commits}

The first five fields are strings. An empty project means all projects.
The last three fields are booleans. The command determines the view:
projects/unread → reports, tasks/status → work, local-changes → local-changes,
housekeeping → housekeeping. If that board already exists in the caller's
window, the CLI calls block.method with method show and the same object as
args, then session.focus_block. The plugin replaces the previous filters.
It rejects a switch while you review a reply or review an action.

| Key | View | Commands |
| --- | --- | --- |
| 1 | Reports | `projects` lists projects. `projects NAME` opens unread entries and decisions for one project. `unread` respects `--decisions` and `--needs-you`. |
| 2 | Work | `tasks` and `status` show coordinator health and workers in order of urgency. Select a local worker and press `J` to focus its pane in this session. |
| 3 | Local Changes | `local-changes` lists local commits and shows recent file statistics. `--commits` puts focus on the details. |
| 4 | Housekeeping | `housekeeping` shows idle tabs, empty sessions and workspace candidates. |

The palette opens these views directly. It does not require a client prompt.
If Rex has not drawn a frame, the board requests a 100 by 24 grid. A connected client supplies its own dimensions.

Press `p` in Local Changes or `x` in Housekeeping to review the command.
Check the target before you press `y`. Any other key cancels. The board
checks its placement and passes separate arguments to the local CLI.
The CLI rechecks the checkout or cleanup target. The board then reloads
the list, even on failure. Check for remaining commits: the head ID
guards the checkout, but repository settings determine what gets pushed.
Only use a session where you trust all connected clients.

The board reads schema 1 of `overview`, `local-changes`, its diff,
`housekeeping`, and the action receipts. Overview reports the manager's
live terminal status and counts distinct deputies assigned to epics.
An unavailable terminal check means unknown, not offline.
