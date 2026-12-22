# Review permissions before starting agents

Jeeves does not install, copy into place, edit, or relax an agent permission policy.
The operator owns these policies.
A task brief, report reply, or intercom message cannot grant permission to bypass them.
If a policy rejects an operation, stop that operation and ask the operator.
Do not disguise the command or use another tool to evade the refusal.

## Session guard

Jeeves audits tool calls by default. Run `jeeves guard report --home PATH` to see counts by role, tool and rule. The private `<state>/guard.jsonl` records these labels only. `none` means neither rule matched. `invalid` means the hook did not recognize the call. Unknown tool names appear as `other`.

- Rule A: Managers and deputies (`coordinate`) can use file tools to write only in the selected home, state or log directory. The watchdog and read-only workers and reviewers (`inspect`) cannot use file tools to write. Regular workers and auto reviewers (`edit`) remain subject to operator policy and their brief.
- Rule B: Do not start hidden agents in any role. Use `jeeves worker launch`. Only a single `--help` or `--version` argument is exempt for direct agent commands. For example, `claude auto-mode --help` can start a session.

To enforce the rules, the operator sets `"guard_enforce": true` in the selected home's `config/jeeves.json`. Time never enables enforcement. No per-call exception exists. `jeeves guard --enforce` tests one hook input with the other arguments from `jeeves guard --help`. Restart sessions after changing the setting: a session launched with enforcement keeps it. A hook returns a refusal or no decision, never permission.

Claude receives `--settings` for this launch. agy receives a private rules directory with `.agents/hooks.json`. Pi uses the bundled extension's `tool_call` event. Run `jeeves doctor` and check the report after a harmless call. Doctor cannot prove that a host loaded a hook. Managed Claude settings can suppress session hooks. Discovery via agy `--add-dir` is unverified and agy can ignore hook failures. These checks prevent mistakes, not hostile actions. Rule A does not inspect shell writes. Rule B recognizes direct commands, not arbitrary scripts or shell expansions. Keep the operator's sandbox and permission rules.

## Before an agy manager dispatches work

Review these operations against the installed sandbox with the operator. Check the selected instance, terminal and task repository separately:

- `worker launch --role reviewer` starts Claude and agy in auto mode and Pi with normal tools. The review-first rule is an instruction, not a sandbox. With `--read-only`, Claude and agy use plan mode and Pi gets `--no-mcp`, inspection tools and native intercom only. Canonical paths limit the launch grants, not filesystem access by the operating system. An agy `--add-dir` is not a read-only mount. Claude also needs the narrow brief directory when it sits outside the project and all approved reference directories. Never place unrelated private files beside the packet.
- Before relying on review, verify that the host permits the worker attachment, event reader and send/reply. Check restrictions on nested delegation and pushes. For `--read-only`, verify that the host denies edits. If a helper is blocked, stop and report it. Do not broaden permissions or switch to auto mode. If hard isolation is required, use operator-provided read-only mounts or decline the launch.
- `worker launch` writes the private launch intent and receipt and asks Rex to create a worker tab. `worker stop` can signal the recorded process and close that tab. Review stop separately; launch approval does not grant stop authority.
- Intercom list, send, ask and reply connect to the instance's private Unix control socket using the caller's registered identity. Confirm the instance and recipient. Do not expose the socket or share the session token.
- A target-repository `jj --no-pager status` may snapshot the working copy. Limit access to the assigned checkout and its metadata, not the whole source tree.
- `br sync --flush-only` writes the ledger export. A traversal warning after a successful SQLite change concerns the export; do not repeat the change.

Record the task, operation and exact path or terminal scope that needs a decision. Leave other work and the event waiter running. An explicit denial ends that operation. Do not request automatic elevation, expand workspace access, or relax credential rules.

The files below are examples for review, not approved policy for your machine:

- [Claude Code example](examples/claude-settings.example.json) uses ordinary `permissions.allow`, `ask`, and `deny` rules.
- [Antigravity CLI (agy) hooks example](examples/agy-hooks.example.json) and [hook script](examples/agy-damage-control.sh) use `PreToolUse` hooks for command and credential-path guardrails.
- [Pi damage-control example](examples/pi-damage-control.example.yaml) uses the version 2 policy format.
- [Doctor guide](doctor.md) explains the read-only installation checks.

These examples use generic rules, not a copy of a personal installation.
They deliberately require approval for most manager operations.
They are not a sandbox or a complete defense against hostile code.
An allowed script, Makefile, extension, or executable can perform actions beyond its command name.
Jeeves examples put the subcommand first. Before you approve a prefix, check which operations and homes it covers. For example, `jeeves worker` includes both `list` and `launch`. If you intend to allow only one invocation, approve that invocation instead.
Review code before running it.

## Claude Code manager

If `CLAUDE_CONFIG_DIR` is set, Claude reads user rules from `settings.json` in that directory.
Otherwise, Claude reads user rules from `~/.claude/settings.json`.
For a manager started in the selected Jeeves home, project rules belong in `<home>/.claude/settings.json`.
Personal project rules belong in `<home>/.claude/settings.local.json`.
Claude can also use auto mode, a classifier-based permission mode, without explicit allow/ask/deny lists.
A top-level `autoMode` key or `permissions.defaultMode` key provides evidence of a configured permission mode.
A `hooks.PreToolUse` key provides evidence of a hook that can inspect tool calls before execution.
Doctor reports the kind of evidence it finds without printing any values.
It checks key presence only. Empty, null, invalid, or inactive values still need operator review.
Other hook events do not count as permission evidence.
Shared project rules require Claude folder trust.
Project settings are not inherited from arbitrary parent folders like `CLAUDE.md`.
Recent Claude versions also read local settings at the repository root, with special worktree rules.
Use Claude's `/status` and permission interface to inspect the effective sources for your installed version.
Do not replace organization-managed policy.

The manager needs the following capabilities within its approved scope:

- Read Beads tasks with `br ready`, `br show`, and task queries. Approve ledger writes separately.
- Inspect local history and diffs with jj or Git. Approve local commits separately. Do not grant pushes by default.
- Inspect Rex sessions and create visible worker terminals after launch approval. Typing into a terminal can execute arbitrary commands.
- Use Jeeves for status, tasks, reports, intercom, and approved ownership operations. Startup requires operator review. Task authority comes from Beads labels, ownership, and the operator's instructions.
- Read approved project folders. Add only specific folders, not the entire user home.

The example allows a few read-only command forms and asks for broader tool use.
Claude gives `deny` rules priority over `ask`, then `allow`.
An `ask` rule can therefore prompt even for a command listed in `allow`.
That conservative overlap is deliberate.
Replace `/absolute/reviewed-projects` with a reviewed project path before using its read rule.
Keep configured executable paths consistent with your rules.
An absolute executable path does not necessarily match a rule for its short name.
Never grant unrestricted `Bash(*)`, permission bypass modes, or blanket Rex approval to avoid prompts.

Read-deny rules cover Claude's Read tool, not every way a shell command can access a file.
Shell wrappers, aliases, command options, alternate publishing tools, and scripts need separate review.
Add your actual credential locations without opening or copying their contents.
Keep environment secrets, private keys, cloud credentials, agent authentication files, and private transcripts outside agent access.

## Antigravity CLI (`agy`) manager, deputies, and workers

Antigravity CLI reads lifecycle hooks from `<home>/.agents/hooks.json` (project scope) and `~/.gemini/config/hooks.json` (user scope), and CLI settings from `~/.gemini/antigravity-cli/settings.json` (or `$ANTIGRAVITY_APP_DATA_DIR/settings.json`).
Jeeves starts `agy` inspections with `--mode plan` and other sessions with `--mode auto`. It does not pass `--dangerously-skip-permissions` or change sandbox settings.
Managers and deputies also use `--add-dir` for the runtime state directory, log directory, and a role-specific `AGENTS.md` directory so coordinator rules survive `/compact`.
Install a reviewed `PreToolUse` hook (see [agy-hooks.example.json](examples/agy-hooks.example.json) and [agy-damage-control.sh](examples/agy-damage-control.sh)) to hard-deny pushes, publishing, destructive deletions, and credential paths across `run_command`, `read_file`, `write_file`, and `edit_file`.
Doctor checks for `PreToolUse` entries in `~/.gemini/config/hooks.json` and `<home>/.agents/hooks.json`, or sandbox/mode/permissions/hooks keys in `settings.json`, when any configured role uses `agy`.

## Pi workers

Pi extensions run with the user's operating-system permissions.
Only install an extension from a source you trust and review.
Pi can load extensions from the agent directory's `extensions/`, explicit `extensions` settings, or installed Pi packages.
Project extensions live under `.pi/` and require Pi project trust.
The agent directory defaults to `~/.pi/agent` and honors `PI_CODING_AGENT_DIR`.
A YAML policy file alone does not install an extension.

For pi-damage-control, the project policy is `.pi/damage-control.yaml`.
The global policy is `<agent-directory>/damage-control.yaml`.
The project policy wins over the global policy. Otherwise the extension uses its bundled default.
A custom policy replaces the default. It does not add rules to it.
Review the bundled default before choosing a custom policy.

The example blocks common pushes, package publication, release publication, delete tools, history-discard commands, and credential paths.
It asks before writes outside the current workspace and blocks shell parse failures.
It does not enumerate every cloud CLI, interpreter, network API, credential location, or destructive command.
Add rules for the actual tools and paths your workers can use.
Use an equivalent safety extension only after reviewing its behavior for shell and file tools.
Do not treat a renamed file as proof that the extension provides equivalent protection.

## Operator installation and review

Before changing any existing policy, keep a private backup and compare its protections with these examples.
Do not replace stronger rules with this starter.
Adapt the examples in a scratch directory first.
The operator, not Jeeves, installs the reviewed settings and extension through each agent's supported workflow.
Do not commit private permission files or machine-specific credential paths to this repository.

After installation, restart or reload the agent through its supported interface.
Inspect loaded extensions in Pi and permission sources in Claude.
Use disposable files and a temporary repository to test harmless denials.
For example, make sure that reading a synthetic `.env` file is refused.
Inspect push and publish rules without sending a real remote write.
Never test credential protection by reading a real credential.
Also make sure that normal task reads and approved local work remain possible.

Run `jeeves doctor --home /absolute/example-home` after the review.
Both safety results are optional. A missing result does not change the command's exit status.
Each missing result points here.
An `ok` result means only that recognizable files, nonempty rule lists, or permission-mode or PreToolUse hook keys exist.
It does not mean that rules cover the task, have folder trust, load successfully, or enforce a security boundary.

Doctor recognizes damage-control-named auto-discovered extensions, explicit local extension paths, and installed ghoseb Pi packages declared in settings.
It checks package entry files rather than accepting a package declaration alone.
Custom equivalents, filtered packages, pinned Git sources, managed Claude policy, CLI-only resources, and repository-root local settings outside the selected home need manual review.
Without a valid selected home, doctor checks only user-level resources.
It never prints rule contents or imports extension code.

## Sources for operator review

Claude's [settings documentation](https://code.claude.com/docs/en/settings) describes file scope, trust, and precedence.
Pi's [extension documentation](https://github.com/badlogic/pi-mono/blob/main/packages/coding-agent/docs/extensions.md) describes resource loading.
The [pi-damage-control documentation](https://github.com/ghoseb/pi-damage-control) describes installation and policy version 2.
Use the documentation for your installed versions before adapting these examples.
No live enforcement test or installation forms part of Jeeves's automated acceptance.
