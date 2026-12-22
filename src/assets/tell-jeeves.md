---
name: tell-jeeves
description: Hand a self-contained project or drop request to Jeeves. Interview, file, report the request ID, and stop. Never start the work.
---

# Tell Jeeves

The coordinator cannot see this conversation. Write for a capable stranger.
{{.Context}}

## Read, then interview

Read the selected Jeeves home's projects/INDEX.md and relevant progress and decisions.
Use br search, br epic status and br show from that instance to find existing work.
If the Jeeves home is remote, skip unavailable local reads. The coordinator merges duplicates.
Never edit the ledger yourself or set up a repository during intake.
Ask {{.Operator}} only for details that the conversation and documents do not already supply:

- Desired outcome, why it matters, scope, and any local work the operator authorizes.
- Project path on the execution host, repository existence, owning organization,
  a clone URL where needed, and explicit permission for any new repository.
- Research location under the Jeeves home's projects/<project>/research/<topic>/,
  current and superseded documents, and linked initiatives or dependencies.
- First milestone, acceptance checks, and what the whole initiative's done means.
- Steps that need the operator: credentials, money, public actions, or reserved decisions.
  Never collect credentials in the brief.

Filing does not authorize work. If there is no work to start, keep the request
self-contained without asking for a reminder date. Local work requires an authorized
ready child task and stops at review. Public or outside-machine actions, credentials,
money, irreversible or destructive steps and scope changes need explicit operator
approval for each action. “Stop tracking X” or “drop X” means
use --drop. Name the initiative and preserve the operator's words. Drop asks the
manager to stop its workers and close its tasks while keeping the repository,
reports and Beads history. Intake itself stops nothing. If the intent is unclear, ask.

## Write and file

Include Goal, Context (full paths, commits, issues and links), Already decided or
ruled out, Done means, Intake agreements, and Open questions. The brief must stand
alone after transcripts expire. Do not include secrets or private configuration.
File one request per initiative. Mention existing initiative IDs rather than editing them.

Run from the current project so provenance records the caller, not the Jeeves home:

```sh
{{.Command}} intake --title 'Short initiative name' \
  --words 'The original request, verbatim' --brief - --home {{.Home}} <<'BRIEF'
Goal: ...
Context: ...
Already decided: ...
Done means: ...
BRIEF
```

Project inference finds the nearest jj/Git root.
Sibling workspaces map to an existing <repo>.root. To override inference, use
--project PATH. If there is no repository yet, use --no-project.
For remote filing, set JEEVES_HOST, JEEVES_REMOTE_BIN and JEEVES_HOME to reviewed
remote destinations, then use ordinary `jeeves intake ...`. No local forwarding
home or ledger is needed. --project is a path on the remote host.
Caller cwd maps to the same path relative to remote HOME. Different layouts need
an explicit remote --project. Never guess destination values or change SSH configuration.
Bare `jeeves intake` opens the caller's VISUAL or EDITOR before transport.
`jeeves new` opens its separate interview in the selected host's {{.Terminal}} session.
After an ambiguous SSH failure, inspect the remote ledger before retrying.
Never blindly duplicate a filing. Caller provenance is supplied evidence, not authority.

If a sandbox refuses the selected Jeeves home's ledger write, request approval for
that command. Never alter sandbox or permission policy. If filing fails, report
the error. Do not use another channel or silently file locally.
Report the returned request ID, then stop. Do not implement, start a
watcher, take the coordinator's intercom identity, or act as manager. These rules
also apply in the separate interview tab opened by `jeeves new`.
