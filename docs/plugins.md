# Jeeves 2.1 plugins

Core works without packages, network access, or a plugin runtime. API 1 supports manual commands, text assets, and one main watcher hook. A hook is a bounded request to a package process. There is no public Zig interface.

Install only code you trust to run as your login user. A separate process limits protocol failures. It does not restrict filesystem or network access. Installation does not schedule work. Only the main operator can enable background checks for a selected home. It does not confine a hostile process that runs as the same user.

## Manage plugins from a session

Run `jeeves skill setup` as your login user. Restart the host. Project and custom-target setup install guide loaders only.

| Host | How to manage Jeeves plugins |
|---|---|
| Claude Code | Use `/jeeves:plugin`. Claude lists the first-party package as `jeeves@skills-dir`. Its own `/plugin` command is unchanged. |
| Pi | Use `/jeeves:plugin` in ordinary and worker sessions. This is a registered command, not a `/skill:` alias. |
| agy | Setup installs the skill `jeeves-plugin`. agy 1.5.25 lists it in `agy plugin list --json`. Dispatch of literal `/jeeves:plugin` or `/jeeves-plugin` has not been verified. Use `jeeves plugin` in a terminal. Keep agy's built-in `/plugin` for agy packages. |

**Verification:** In a disposable home, Claude Code 2.1.335 reported `jeeves:plugin` in its manifest check and listed the installed skill and session-start hook. No one typed the command in an interactive Claude session during this check. For Pi, an automated fixture loaded the installed extension and called its registered handler in ordinary and worker environments. It checked argument boundaries, terminal handoff and remote refusal, not interactive dispatch. For agy, the check covered installation and listing only.

With no arguments, the menu lists installed packages and shows the default install scope and available actions. It does not fetch or run a plugin. For example, `/jeeves:plugin install OWNER/REPO` shows the terminal command to run. A handoff does **not** install the plugin. The operator reviews the proposal and answers the CLI in their own terminal. The adapters do not bypass role checks or clear `JEEVES_HOST`. Plugin operations refuse remote invocation.

In fresh Claude Code and Pi sessions, Jeeves lists enabled skills as qualified `jeeves skill show ID/NAME` commands. Managed agy sessions get instructions to read the same list with `jeeves plugin discover-skills`. A disabled selection hides its guides. Private prompts are never listed. For the upgrade from 2.0, [stop, reconcile and reinstall before granting a new schedule](install.md#upgrade-from-20).

## Install a portable package

Run `jeeves plugin install OWNER/REPO` or use its HTTPS GitHub repository URL. Jeeves resolves the default branch to a commit, downloads that snapshot, and asks you to review the package. Updates track the recorded branch, even after the repository chooses a different default. Jeeves does not check out a working tree or run setup scripts. A GitHub Release is not required.

A portable package declares its name, version, and description in `.claude-plugin/plugin.json`. Jeeves reads `skills/NAME/SKILL.md` and keeps sibling reference files in the package. To read a skill without a connection, run `jeeves skill show ID/NAME`. Claude hooks, commands, agents, MCP servers and language servers do not run in Jeeves. Install and status output identify unsupported components.

Only packages with Jeeves contributions need `.jeeves-plugin/plugin.json`. Set `api` to `2`. The sidecar accepts the command, prompt, hook, prerequisite and configuration-example declarations below. Arrays default to empty. Only commands and hooks require an executable entry. The portable manifest supplies the ID and version.

## Use a marketplace

A marketplace is a catalog of package sources. If a repository contains only a catalog, install prints the choices and stops. If it also contains a root package, install selects the package. To select the catalog instead, use these commands:

```sh
jeeves plugin marketplace add example/guides
jeeves plugin list --available
jeeves plugin install style-guide@guides
jeeves plugin marketplace update guides
jeeves plugin update style-guide
jeeves plugin marketplace remove guides
```

A relative source starts with `./` and uses the catalog snapshot. An external GitHub source uses its own commit. To register a local catalog, give its directory or its `.claude-plugin/marketplace.json` file to `marketplace add`. Jeeves saves a bounded copy identified by a content digest. Refreshing or removing a catalog leaves installed packages unchanged. If an entry changes origin, update refuses the substitution. No catalog or author field makes a package official.

## Choose a scope

Installation defaults to the user scope. Add `--scope project` or `--scope local` to select a revision for the current checkout. Outside a Git or jj checkout, the current directory identifies the project. Jeeves stores both selections under your login, not in the checkout. Copying a checkout grants no execution or download authority.

Local takes precedence over project, then user. Run `jeeves plugin status ID` to inspect the selected source and revision. Use `plugin disable ID --scope local` to mask an inherited selection without installing a second copy. Session changes do not change background work. Reload the host session after changing a selection.

## Legacy API 1 packages

For a working example, see [Write a plugin](plugin-authoring.md). Place `plugin.json` at the archive root. Paths in the manifest start at that root.

The following rules define the whole schema. Decode one UTF-8 JSON object. Reject trailing data, duplicate keys, unknown fields, missing required fields, nulls, and wrong types. Apply the same closed-object rules to each nested object and protocol message unless a rule names an exception.

| Field | Type and rule |
|---|---|
| `api` | Integer `1`. Refuse every other value. The core release number and the plugin release number do not select an API. |
| `id` | ASCII string matching `^[a-z][a-z0-9_-]*$`, at most 64 bytes. Keep `_` distinct from `-`. |
| `version` | String with three decimal integers separated by periods. No leading zeros except `0`. No prefix, suffix, or build metadata in API 1. Compare components numerically. |
| `description` | One line of plain text, 1 to 240 UTF-8 bytes. |
| `entry` | Path to one regular executable file. Commands and hooks share it. No implicit entry or executable search. |
| `commands` | Array of `{name,home,role,mode}` strings. `home` is `required` or `optional`. `role` is `main` or `any`. `main` requires `required` and rejects deputy and worker contexts. `mode` is `command` or `watch.tick`. The latter requires `main` and a declared tick hook. |
| `skills` | Array of `{name,file}` strings. Each file is a UTF-8 Markdown guide. |
| `prompts` | Optional array of `{name,file}` strings, default `[]`. Each file is a UTF-8 worker brief, not a skill loader. |
| `hooks` | Empty array or `[{"name":"watch.tick","effects":["worker.request"]}]`. An empty `effects` array permits idle results only. A worker request requires a declared prompt named `review`. |
| `prerequisites` | Array of `{kind,value}` strings. For `executable`, value is a basename on the dispatch PATH. For `file`, value is a regular file path in the package. No probes, version commands, or installation actions. |
| `config_example` | Optional path to a UTF-8 JSON object. Show as data. Never apply it automatically. |
| `metadata` | Optional object of string keys and string values for display only. No required features or effects here. |

Command and asset names match `^[a-z][a-z0-9_-]{0,63}$`. Reject duplicate names within a contribution list, duplicate prerequisite pairs, and names shared by skills and prompts. Each array holds at most 128 entries. Strings cannot contain NUL. Reject control characters in display fields. Escape untrusted fields for the output terminal. Reject unsupported capabilities rather than ignoring them. A future incompatible schema needs another API number.

Paths use `/` and ASCII letters, digits, `.`, `_`, and `-` in each component. Reject absolute paths, empty components, `.` and `..`, links, and paths over 1,024 bytes. Require all declared files at registration and use. Read at most 64 KiB for the manifest and each declared text asset. Refuse invalid UTF-8 or NUL in text. Use no-follow opens under the approved root. Reject duplicate archive paths, including case collisions, special files, hard links, symbolic links, and file/directory conflicts. Limit the archive to 64 MiB compressed, 128 MiB expanded, and 4,096 entries. Stage only regular files and directories. Strip special permission bits.

## Installations, receipts, and authority

Use `~/.local/share/jeeves/plugins` as the registry. Under it, `<id>/<digest>/` holds the immutable extracted tree. A digest identifies the archive bytes or the selected catalog subtree by SHA-256. `.receipts/<id>.json` selects one active tree or development link. The registry belongs to the login user. Refuse writable-by-others roots, symlink components within the registry, and registry paths inside a selected project. Write directories privately and receipt files with mode 0600. Do not edit an installed tree. Stage a copy, check it, and publish it before replacing the receipt. Serialize registration changes by ID. Readers see the old or new complete receipt.

Install, update, and uninstall return a receipt. This example shows the original API 1 fields:

```json
{"api":1,"operation":"install","id":"spring_cleaning","version":"1.0.0","source":"unravel-team/jeeves@spring_cleaning-v1.0.0","root":"/example/registry/spring_cleaning/DIGEST","digest":"DIGEST","previous_digest":null,"generation":"GENERATION","active":true}
```

`DIGEST` stands for the archive digest. `root` is canonical and absolute. `source` is the release locator or canonical local archive path. `operation` is `install`, `upgrade`, `link`, or `remove`. Install and link require no active receipt. Link records the canonical development directory path as source and root, with null digest. Upgrade records the old digest in `previous_digest`. An archive upgrade needs the same ID, a higher version and an active immutable package. Each new Git commit requires review. The display version can stay the same. Keep the same repository or canonical local archive path. To switch sources, remove the old installation first. Remove writes a tombstone with `active:false` and the old source, root, version, and digest. Only upgrade sets `previous_digest`. Subsequent installs ignore tombstones for ID availability. A failed operation preserves the prior selection.

Core keeps the home switch, tick status and worker receipts under `~/.local/state/jeeves/instances/<home-key>/plugin-jobs/<id>/`. The key is the SHA-256 digest of the canonical home path. A project checkout cannot supply these files or select their location. Only the main operator can enable an installed immutable package with a declared hook. The switch records its installation generation. If the hook and effects stay the same, a same-origin upgrade keeps this value. A change of effects or reinstallation requires a fresh enable. Disabling stops future ticks, not an active job. Removal retains package trees, job receipts and private output.

## Operator commands

`--home PATH` selects the Jeeves home anywhere before `--`. Square brackets below mean optional arguments. No PATH discovery of plugins, top-level aliases, implicit installs, or automatic upgrades. If `JEEVES_HOST` is nonempty, allow local plugin help but reject other plugin commands and qualified asset operations **before** generic SSH routing. Refuse forwarded plugin requests on the receiver too. Preserve forwarding provenance separately from `JEEVES_HOST`. Never fall back to local execution.

```text
jeeves plugin install SOURCE [--sha256 HEX] [--json]
jeeves plugin link DIR [--json]
jeeves plugin list [--available] [--scope S] [--json]
jeeves plugin status [ID] [--json]
jeeves plugin validate PATH [--json]
jeeves plugin update ID [--scope S]
jeeves plugin enable ID [--scope S]
jeeves plugin disable ID [--scope S]
jeeves plugin uninstall ID [--scope S]
jeeves plugin run ID VERB [ARG ...]
jeeves plugin upgrade ID SOURCE [--sha256 HEX] [--json]
jeeves plugin remove ID [--json]
jeeves [--home PATH] plugin gc [--json]
jeeves --home PATH plugin schedule enable ID [--json]
jeeves --home PATH plugin schedule disable ID [--json]
jeeves --home PATH plugin resolve ID RUN_KEY {launched|abandoned} [--json]
```

Run `plugin gc` to remove unused package trees and abandoned staging directories after one day. It skips locked trees and keeps the active digest and any digest in an open or unknown job receipt, across all instances. If it cannot read the receipts for a plugin, it does not delete its trees. With explicit `--home PATH`, it removes abandoned tick snapshots for that home after one day. It removes closed receipts and their job records after 30 days. It leaves plugin-owned state and unmarked directories alone. Stop any processes running an older Jeeves binary before the first cleanup: they do not hold tree locks.

Official installs check the published checksum without a prompt. For third-party installs and upgrades, inspect the source, version, digest, commands, hooks and effects. Answer `y` or `yes` on the controlling terminal to continue. The default is no. JSON output does not give consent. A development link has one warning because future edits run immediately. Schedule enable and disable return the ID and the new `enabled` value. Session enable and disable report the session override. Install, link, upgrade, and remove return the receipt. Human output names the ID, operation, version, and link or digest. `list` returns active IDs in byte order. In JSON it returns an array of the same objects as `info`:

```json
{"receipt":{},"manifest":{},"enabled":false,"problems":[],"last_tick":null}
```

Here `{}` stands for the full object above. If the manifest is invalid, return null and list the reasons in `problems` (strings). Without an explicit home, `enabled` is false. `last_tick` is null or `{observed_at,status,failures,reason,run_key}` for that home, with a UTC timestamp, `idle`, `review_requested`, or `failed`, and a consecutive failure count. A successful tick has no failure reason. An idle tick has no run key. Human output distinguishes installed, linked, enabled, and unavailable. Missing optional packages never fail core startup. An invalid package affects only its own commands. Usage errors exit 2. Other core failures exit 1. Errors name the operation, ID or source, offending field or path, and reason on stderr. Successful JSON output is one value and a newline on stdout.

### Manual execution

Resolve the active receipt. Make sure that the manifest, declared verb, entry, prerequisites, home, and role remain valid. For an optional home use only an explicit `--home` or `JEEVES_HOME`. A required home uses normal core resolution. Run `[absolute_entry, verb, ...args]` in the caller's working directory. After Jeeves extracts the home selector, pass the remaining arguments after the verb unchanged, including `--json` and `--`. To pass a literal `--home` to the plugin, put it after `--` or specify the Jeeves home before `plugin`. Do not invoke a shell. Stream all three standard descriptors without capture or JSON wrapping. Return the child exit code, or 128 plus the signal number. Only `mode:watch.tick` uses the special protocol below. It accepts no arguments and prints the idle result or core launch receipt as JSON.

Start with an empty environment. Supply `HOME` for the login user and `PATH` with only absolute entries from the operator PATH, in their original order. Drop empty and relative entries (including `.`). Also copy the operator's values for `USER`, `LOGNAME`, `TMPDIR`, `LANG`, `LC_*`, `TERM`, and `TZ`. Omit unset variables. Supply these additional variables:

| Name | Value |
|---|---|
| `JEEVES_BIN` | Absolute path to the running core executable |
| `JEEVES_PLUGIN_API`, `JEEVES_PLUGIN_ID`, `JEEVES_PLUGIN_ROOT` | `1`, active ID, and absolute package root |
| `JEEVES_HOME`, `JEEVES_REPO_ROOT` | Canonical selected home and its repository root. If no root is configured, `JEEVES_REPO_ROOT` is absent and `{{repo_root}}` stays literal. |
| `JEEVES_PLUGIN_CONFIG` | `<home>/config/plugins/<id>.json`, possibly absent |
| `JEEVES_PLUGIN_STATE`, `JEEVES_PLUGIN_LOG` | `<instance-state>/plugins/<id>` and `<instance-log>/plugins/<id>` using the normal instance roots |

If the instance has no log directory, use `<instance-state>/logs` as the instance log root. Omit the last three rows without a home. Create private state and log directories only for execution. Pass no manager credentials, intercom token, remote routing variables, or environment overlays. If a prerequisite is missing, report it in `info` and `doctor`. Refuse execution, not installation. A plugin owns its configuration schema. Spring inventory needs none.

### Read home activity

Run `"$JEEVES_BIN" --home "$JEEVES_HOME" activity --json` to read activity for one home. Version 1 returns `api: 1`, sorted lists of `coordinator_ids`, `watchdog_ids`, and `open_job_labels`, the configured `watch_interval_seconds`, and two SHA-256 digests: `beads_digest` and `inbox_digest`. Compare digests for equality. The reply contains no message bodies or credentials. Only this query reads Beads and inboxes for the activity report. Ordinary ticks do not call it. The query keeps a private cache of logical digests and open job labels. It checks the source paths, inodes, sizes and change times before reusing a result. A change to the watchdog session IDs also invalidates the inbox digest. If Jeeves cannot identify a local ledger, it asks Beads for fresh rows.

### Text without execution

`jeeves skill show ID/NAME` reads the declared skill. Use `jeeves plugin info ID` to discover prompts and `jeeves prompt show ID/NAME` to read one. Show writes only bounded Markdown to stdout. Replace only literal `{{plugin_id}}` and `{{plugin_root}}`, plus `{{home}}` and `{{repo_root}}` with explicit `--home`. Leave home tokens literal in neutral output. Perform one pass with no includes, evaluation, or recursive substitution. Help, list, info, show, status, and doctor read metadata and files only. They never run a plugin, interpreter probe, or release lookup.

`jeeves skill setup|status|remove ID/NAME` uses existing skill ownership rules. Use the qualified ID as the owner and a distinct loader directory `jeeves-plugin-ID--NAME`. If another name produces the same directory, refuse setup. Remember the installed content digest. Never overwrite or remove unmanaged or edited content. Report drift and retain it for the operator. Install does not set up skills or prompts. On removal, drop only unchanged owned loaders. A worker prompt never enters the skill search path.

## One bounded review protocol

Only the main watcher schedules ticks. Use its existing cadence. Do not create a timer service. Per home and ID allow one invocation across processes, including manual requests. Drop overlapping ticks without a backlog. A concurrent manual request fails as busy. Keep the heartbeat independent of child I/O and waits. Manual dispatch requires an immutable package and an explicit home. It permits one bounded check and any declared worker launch. Automatic dispatch also requires the home switch. Run `[absolute_entry,"hook","watch.tick"]` with the selected home as working directory. Send one object and close stdin:

```json
{"api":1,"id":"session_learning","hook":"watch.tick","invocation_id":"0123456789abcdef0123456789abcdef","home":"/example/home","observed_at":"2026-12-02T15:04:05Z"}
```

Generate a fresh random 128-bit lowercase hex invocation ID. Times use UTC RFC 3339 at whole seconds. Accept exactly one of these stdout objects and exit 0:

```json
{"api":1,"status":"idle"}
```
```json
{"api":1,"status":"review_requested","run_key":"RUN_SHA256"}
```

The run key is lowercase SHA-256 of the plugin's stable logical job identity, not the invocation ID. For learning, hash UTF-8 compact JSON `[canonical_workspace,since,until]` with UTC window boundaries. Freeze the proposed window and key durably before responding. Reuse them across restarts until reconciliation. Core reads the private regular file `runs/<run_key>/input.json` beneath plugin state. Disallow links. It contains plugin-owned input, not core launch instructions. The prompt names a manifest asset. Core reads `workspace` and `persona` from the selected plugin configuration and uses the declared `review` prompt. The hook cannot set launch fields. Reject undeclared fields, shell commands, agent choices, environment, or policy overrides.

Limit wall time to 30 seconds including pipe reads. Limit stdout to 16 KiB and stderr to 8 KiB. Drain both concurrently. On excess, timeout, or cancellation, terminate the process group and reap the child. Any failure, including invalid UTF-8, nonzero status, or trailing non-whitespace, means no launch. Store the status, time, failure count, short reason, and any valid run key. When a scheduled tick first fails, notify the coordinator with a `plugin-tick-failed` event. Never log raw protocol input or diagnostics by default. After failure, wait at least `min(3600, 30 * 2^(failures-1))` seconds before another scheduled attempt. Persist the next eligible time. Success resets backoff. A broken package must not delay other work.

### What core supplies and what it records

Session learning reads its own Beads, inbox, and session evidence. Other plugins do not incur this cost. Exclude coordinator and watchdog sessions. Require two hours of unchanged evidence, a reviewed policy digest, a clean approved workspace, and no pending review Bead. If configuration is missing, the check reports the missing setup. Consume an empty window privately without notifying the manager. Never advance past an unexamined window on error.

Before effects, core locks the private job directory and consults `runs/<run_key>.json` there. The receipt schema is `{api:1,id,digest,run_key,phase,bead,worker_id,confirmed}`. The Bead and worker IDs are strings or null. `confirmed` records whether the operator attested to the launch. Phases are `intent`, `launched`, `unknown`, and `closed`. Persist intent atomically **before** creating a Bead, group, or tab. Only one owner can dispatch that key, even across upgrades. Make sure that the endpoint is local and the configured worker, workspace, approved persona, prompt, and policy still match admission. Core creates and records the Bead, opens the visible worker through its terminal backend, and records the worker identity. Core supplies intercom and the selected worker's normal permission rules. Include the pinned entry path, private input path, approved persona, and coordinator in the brief as data. Never take a worker argv from the plugin.

Record `launched` only after a durable terminal receipt identifies the worker. Notify the coordinator once by run key. Launch is not review completion. When the tracked work ends, mark `closed`. Effects can survive a failure after intent. Match existing evidence by run key on restart. If evidence does not establish the outcome, record `unknown` and block new launches for that job. Inspect the Bead and terminal. For a proven launch, use `plugin resolve ID RUN_KEY launched`. If the receipt has no recorded Bead, your approval closes it. If no launch needs tracking, use `abandoned` to release the key for retry. Type `yes` at the terminal for either choice. Never replay an ambiguous effect automatically. Core retains the pinned tree through closure. Repeated requests return the recorded receipt without new effects.

For tick processes only, also supply `JEEVES_PLUGIN_RECEIPTS`, a private snapshot directory with one `<run_key>.json` per outstanding or completed request for this ID and home. Expose only the receipt schema above, never writable core authority paths. Refresh before each invocation. Learning reconciles its frozen window first. On `launched` or `closed`, record the window as processed once. On intent or unknown, retain the cursor and stop. No receipt means no proven launch. Retry the frozen key while the configuration matches. After a configuration change, collect a fresh quiet window. Do not count an idle response as a completed review.

## Build, try, and release

Each bundled plugin has its own Zig module root at `plugins/<id>/main.zig`. Its implementation lives in `plugins/<id>/src/`. Both packages use schema-free helpers from `src/common/`. Neither package imports the core runtime.

Keep first-party sources under `plugins/spring_cleaning/` and `plugins/session_learning/`. Each owns its manifest, assets, entry build, and version. Shared Zig utilities remain internal. Spring declares the `inventory` command. Learning declares `extract` with optional home, any role, and command mode. It declares `check` with required home, main role, and `watch.tick` mode. It declares the `review` prompt and the `worker.request` effect.

To build spring inventory from this repository, run `zig build spring-cleaning`. From a local terminal, run `jeeves plugin link zig-out/plugins/spring_cleaning`. To inspect the package without running it, use `jeeves plugin info spring_cleaning --json`. Core does not install this package.

For learning, run `zig build session-learning`. The package appears in `zig-out/plugins/session_learning`. A development link supports `extract`, but not `check`. To try `check`, install the official release with `jeeves plugin install session_learning`. Set up `config/plugins/session_learning.json` in the selected home. Use the standalone job's source and policy fields, but choose `initial_since` explicitly. The package does not use `session_label`. Core chooses the terminal group. Set `workspace` and `persona` in the learning configuration. Core uses the instance worker and main coordinator with the declared `review` prompt. Then run `jeeves --home PATH plugin run session_learning check`. This command does not enable a watcher.

To schedule the hook on each main watcher poll, run `jeeves --home PATH plugin schedule enable session_learning`. You do not need to restart the watcher. To stop future automatic runs, use `jeeves --home PATH plugin schedule disable session_learning`. This does not cancel a run in progress. The retry delay starts at the end of a failed run. You can still run the hook manually during that delay.

For an agy review worker, the operator can list extra directories in `review_dirs` in the home's `config/plugins/ID.json`. Relative paths start at the selected home. An explicit list replaces the defaults. Use `[]` for no extra grants. If the list is absent, only `session_learning` gets extra grants from its existing `output_dir` and named source paths. Core checks these paths before creating a Bead or tab. Neither the hook reply nor the contents of `input.json` grant access.

For each launch, core records the original worker state directory, ledger tool, and coordinator event path outside the plugin's receipt snapshot. It adds one `plugin-review-launched` event per run key. On restart, core uses the original paths instead of a new home configuration.

A gap longer than half an extra polling interval (at most 15 minutes between observations) starts a new quiet period. If a window has an ambiguous receipt, inspect the review Bead and terminal before taking further action. Core keeps old package trees even after removal. This lets a worker finish with the extractor that it started with.

For a binary release, specify `OWNER/REPO@ID-vVERSION` or use an official ID. Jeeves prefers the platform archive over `-any.tar.gz`. A bare repository name never selects a release. For private releases, give `gh` access to the repository. Jeeves never passes its token to a plugin.

Jeeves verifies the release archive against `SHA256SUMS`. This detects corruption, not publisher compromise. For a local archive, the digest identifies the bytes, not the publisher. To compare either source against an independent digest, add `--sha256 HEX`. Only catalog releases can install the official IDs. Use `link` for local development. No installation builds or runs plugin code.

### Breaking installer and learning cursor handoff

1. Stop the 1.x watcher. Finish active reviews and reconcile outstanding Beads with their terminal receipts.
2. Preserve the old configuration, private cursor, skip records, job evidence, and output. A poll does not prove progress.
3. Run the 2.0 installer. Do not run `jeeves update` from 1.x. Its embedded installer expects three executables. Review any old helpers the installer reports. It does not remove them.
4. Install the official packages you need with `jeeves plugin install spring_cleaning` or `jeeves plugin install session_learning`. Core updates leave plugins unchanged.
5. Review `config/plugins/session_learning.json`, source roots, workspace, persona, and policy digest. Record an explicit `initial_since` from the last proven processed boundary or a deliberate operator choice. Do not copy grants or replay the old window.
6. Run `jeeves skill status` before `jeeves skill setup`. For the spring guide, run `jeeves skill setup spring_cleaning/spring-clean`. Inspect edited or obsolete loaders separately. Do not overwrite operator prompts.
7. Run `jeeves --home HOME plugin run session_learning check` for one check. To allow automatic reviews, run `jeeves --home HOME plugin schedule enable session_learning`.
