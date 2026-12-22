# Daily commands in Rex

With a local stdout TTY and a caller identified by REX_SESSION_ID and REX_BLOCK_ID
(or Rex's REX_SESSION and REX_BLOCK; a pane ID alone can resolve the
session through whoami or session.view), Jeeves checks block_creator.list for
org.jeeves.cockpit on the local host. It never starts Rex or guesses a tab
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
args, then session.focus_block. The plugin should replace the previous filters.
