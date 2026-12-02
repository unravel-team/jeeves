# Jeeves 2.0 local plugin contract

Jeeves 2.0 implements this local plugin contract. Core works without packages, network access, or a plugin runtime. API 1 supports manual commands, text assets, and one main watcher hook. A hook is a bounded request to a package process. There is no public Zig interface.

Install only code you trust to run as your login user. A separate process limits protocol failures. It does not restrict filesystem or network access. Grants control what **core** does for a plugin. Neither an agent, a project file, nor a prompt grants authority.

## What an author ships

Ship a standalone binary or a script that uses system tools. API 1 accepts ASCII filenames and at most 4,096 entries. Use only regular files and directories. Do not include symbolic links or hard links.

To package the contents of `pkg`, run:

```sh
tar -czf pkg.tar.gz -C pkg .
```

Place `plugin.json` at the archive root. Paths in it start at that root. For example:

```json
{
  "api": 1,
  "id": "spring_cleaning",
  "version": "1.0.0",
  "description": "Report cleanup candidates without changing the machine",
  "entry": "bin/inventory",
  "commands": [{"name":"inventory","home":"required","role":"main","mode":"command"}],
  "skills": [{"name":"spring-clean","file":"skills/spring-clean.md"}],
  "hooks": [],
  "prerequisites": []
}
```

The following rules define the whole schema. Decode one UTF-8 JSON object. Reject trailing data, duplicate keys, unknown fields, missing required fields, nulls, and wrong types. Apply the same closed-object rules to each nested object and protocol message unless a rule names an exception.

| Field | Type and rule |
|---|---|
| `api` | Integer `1`. Refuse every other value. The core release number and the plugin release number do not select an API. |
| `id` | ASCII string matching `^[a-z][a-z0-9_]*$`, at most 64 bytes. Keep `_` distinct from `-`. |
| `version` | String with three decimal integers separated by periods. No leading zeros except `0`. No prefix, suffix, or build metadata in API 1. Compare components numerically. |
| `description` | One line of plain text, 1 to 240 UTF-8 bytes. |
| `entry` | Path to one regular executable file. Commands and hooks share it. No implicit entry or executable search. |
| `commands` | Array of `{name,home,role,mode}` strings. `home` is `required` or `optional`. `role` is `main` or `any`. `main` requires `required` and rejects deputy and worker contexts. `mode` is `command` or `watch.tick`. The latter requires `main` and a declared tick hook. |
| `skills` | Array of `{name,file}` strings. Each file is a UTF-8 Markdown guide. |
| `prompts` | Optional array of `{name,file}` strings, default `[]`. Each file is a UTF-8 worker brief, not a skill loader. |
| `hooks` | Empty array or `[{"name":"watch.tick","effects":["worker.request"]}]`. An empty `effects` array permits idle results only. A worker request requires at least one declared prompt. |
| `prerequisites` | Array of `{kind,value}` strings. For `executable`, value is a basename on the dispatch PATH. For `file`, value is a regular file path in the package. No probes, version commands, or installation actions. |
| `config_example` | Optional path to a UTF-8 JSON object. Show as data. Never apply it automatically. |
| `metadata` | Optional object of string keys and string values for display only. No required features or effects here. |

Command and asset names match `^[a-z][a-z0-9_-]{0,63}$`. Reject duplicate names within a contribution list, duplicate prerequisite pairs, and names shared by skills and prompts. Each array holds at most 128 entries. Strings cannot contain NUL. Reject control characters in display fields. Escape untrusted fields for the output terminal. Reject unsupported capabilities rather than ignoring them. A future incompatible schema needs another API number.

Paths use `/` and ASCII letters, digits, `.`, `_`, and `-` in each component. Reject absolute paths, empty components, `.` and `..`, links, and paths over 1,024 bytes. Require all declared files at registration and use. Read at most 64 KiB for the manifest and each declared text asset. Refuse invalid UTF-8 or NUL in text. Use no-follow opens under the approved root. Reject duplicate archive paths, including case collisions, special files, hard links, symbolic links, and file/directory conflicts. Limit the archive to 64 MiB compressed, 128 MiB expanded, and 4,096 entries. Stage only regular files and directories. Strip special permission bits.

## Installations, receipts, and authority

Use `~/.local/share/jeeves/plugins` as the registry. Under it, `<id>/<digest>/` holds the immutable extracted tree. A digest is the 64 lowercase hexadecimal digits of SHA-256 over the exact compressed archive. `.receipts/<id>.json` selects one active tree or development link. The registry belongs to the login user. Refuse writable-by-others roots, symlink components within the registry, and registry paths inside a selected project. Write directories privately and receipt files with mode 0600. Do not edit an installed tree. Stage a copy, validate it, and publish it before replacing the receipt. Serialize registration changes by ID. Readers see the old or new complete receipt.

Use this exact receipt object for disk and for successful mutation output:

```json
{"api":1,"operation":"install","id":"spring_cleaning","version":"1.0.0","source":"acme/tools@spring_cleaning-v1.0.0","root":"/example/registry/spring_cleaning/DIGEST","digest":"DIGEST","previous_digest":null,"active":true}
```

`DIGEST` stands for the archive digest. `root` is canonical and absolute. `source` is the release locator or canonical local archive path. `operation` is `install`, `upgrade`, `link`, or `remove`. Install and link require no active receipt. Link records the canonical development directory path as source and root, with null digest. Upgrade records the old digest in `previous_digest`. An upgrade needs the same ID, a strictly higher version, the new digest pin, and an active immutable package. Two release locators must name the same repository. Local archives can come from different directories. You can switch between a release locator and a local archive. Remove writes a tombstone with `active:false` and the old source, root, version, and digest. Only upgrade sets `previous_digest`. Subsequent installs ignore tombstones for ID availability. A failed operation preserves the prior selection.

The authority directory is `~/.local/state/jeeves/plugin-authority/<home-key>/<id>/`. The home key is SHA-256 of the canonical absolute home path as UTF-8, with no trailing newline. Reject overlap with the home or its repository. Never derive this directory from editable home configuration. Apply the registry ownership and private write rules here. `grant.json` has this form:

```json
{"api":1,"home":"/example/home","id":"session_learning","digest":"DIGEST","watch_tick":false,"worker_request":{"workspace":"/example/review","prompt":"review","coordinator":"manager","persona":"learning"}}
```

Without worker authority, set `worker_request` to null. The four strings are operator-approved values, not defaults from a response. Canonicalize the workspace. Display the execution host, source, version, digest, capabilities, selected worker, assets, and exact grant before approval. Installation alone grants nothing. Only the main local operator can enable a capability. Refuse links. Require a new approval after upgrade, removal, or reinstall, even for the same digest. Invalidate old grants before publishing a replacement or tombstone. Serialize grant admission with registry mutations. Revoke before starting another effect, not after it. Keep installed versions while a worker uses their extractor or prompt. If use is uncertain, retain the tree. Removal never deletes a development directory, configuration, private output, history, or edited asset.

## Operator commands

`--home PATH` is a core option before the command. Square brackets below mean optional arguments. No PATH discovery of plugins, top-level aliases, implicit installs, or automatic upgrades. If `JEEVES_HOST` is nonempty, reject the plugin envelope and qualified asset operations **before** generic SSH routing. Refuse forwarded plugin requests on the receiver too. Preserve forwarding provenance separately from `JEEVES_HOST`. Never fall back to local execution.

```text
jeeves plugin install SOURCE --sha256 HEX [--json]
jeeves plugin link DIR [--json]
jeeves plugin list [--json]
jeeves plugin info ID [--json]
jeeves plugin run ID VERB [ARG ...]
jeeves plugin upgrade ID SOURCE --sha256 HEX [--json]
jeeves plugin remove ID [--json]
jeeves --home PATH plugin enable ID worker.request --workspace DIR --prompt NAME --coordinator NAME --persona NAME [--json]
jeeves --home PATH plugin enable ID watch.tick [--json]
jeeves --home PATH plugin disable ID {worker.request|watch.tick} [--json]
```

For a mutation, show the proposed action on the controlling terminal and require a literal `yes` line there. With no terminal, refuse. JSON mode does not mean consent. For install or upgrade, show files, prerequisites, assets, effects, and source and digest changes first. For a link, show that future edits run without another install. Disable removes only the named capability. Removing worker authority leaves idle ticks possible. Enable and disable return the resulting grant. Install, link, upgrade, and remove return the receipt. Human output names the ID, operation, version, and link or digest. `list` returns active IDs in byte order. In JSON it returns an array of the same objects as `info`:

```json
{"receipt":{},"manifest":{},"grant":null,"problems":[],"last_tick":null}
```

Here `{}` stands for the full object above. If the manifest is invalid, return null and list the reasons in `problems` (strings). Only include a grant value for the explicitly selected home and active digest. `last_tick` is null or `{observed_at,status,failures}` for that home, with a UTC timestamp, `idle`, `review_requested`, or `failed`, and a consecutive failure count. Human output distinguishes installed, linked, enabled, and unavailable. Missing optional packages never fail core startup. An invalid package affects only its own commands. Usage errors exit 2. Other core failures exit 1. Errors name the operation, ID or source, offending field or path, and reason on stderr. Successful JSON output is one value and a newline on stdout.

### Manual execution

Resolve the active receipt. Make sure that the manifest, declared verb, entry, prerequisites, home, and role remain valid. For an optional home use only an explicit `--home` or `JEEVES_HOME`. A required home uses normal core resolution. Run `[absolute_entry, verb, ...args]` in the caller's working directory. Pass every argument after the verb unchanged, including `--json` and `--`. Do not invoke a shell. Stream all three standard descriptors without capture or JSON wrapping. Return the child exit code, or 128 plus the signal number. Only `mode:watch.tick` uses the special protocol below. It accepts no arguments and prints the validated idle result or core launch receipt as JSON.

Start with an empty environment. Supply `HOME` for the login user and `PATH` with only absolute entries from the operator PATH, in their original order. Drop empty and relative entries (including `.`). Also copy the operator's values for `USER`, `LOGNAME`, `TMPDIR`, `LANG`, `LC_*`, `TERM`, and `TZ`. Omit unset variables. Supply these additional variables:

| Name | Value |
|---|---|
| `JEEVES_BIN` | Absolute path to the running core executable |
| `JEEVES_PLUGIN_API`, `JEEVES_PLUGIN_ID`, `JEEVES_PLUGIN_ROOT` | `1`, active ID, and absolute package root |
| `JEEVES_HOME`, `JEEVES_REPO_ROOT` | Canonical selected home and its resolved repository root |
| `JEEVES_PLUGIN_CONFIG` | `<home>/config/plugins/<id>.json`, possibly absent |
| `JEEVES_PLUGIN_STATE`, `JEEVES_PLUGIN_LOG` | `<instance-state>/plugins/<id>` and `<instance-log>/plugins/<id>` using the normal instance roots |

If the instance has no log directory, use `<instance-state>/logs` as the instance log root. Omit the last three rows without a home. Create private state and log directories only for execution. Pass no manager credentials, intercom token, remote routing variables, or environment overlays. If a prerequisite is missing, report it in `info` and `doctor`. Refuse execution, not installation. A plugin owns its configuration schema. Spring inventory needs none.

### Text without execution

`jeeves skill show ID/NAME` reads the declared skill. Use `jeeves plugin info ID` to discover prompts and `jeeves prompt show ID/NAME` to read one. Show writes only bounded Markdown to stdout. Replace only literal `{{plugin_id}}` and `{{plugin_root}}`, plus `{{home}}` and `{{repo_root}}` with explicit `--home`. Leave home tokens literal in neutral output. Perform one pass with no includes, evaluation, or recursive substitution. Help, list, info, show, status, and doctor read metadata and files only. They never run a plugin, interpreter probe, or release lookup.

`jeeves skill setup|status|remove ID/NAME` uses existing skill ownership rules. Use the qualified ID as the owner and a distinct loader directory `jeeves-plugin-ID--NAME`. If another name produces the same directory, refuse setup. Remember the installed content digest. Never overwrite or remove unmanaged or edited content. Report drift and retain it for the operator. Install does not set up skills or prompts. On removal, drop only unchanged owned loaders. A worker prompt never enters the skill search path.

## One bounded review protocol

Only the main watcher schedules ticks. Use its existing cadence. Do not create a timer service. Per home and ID allow one invocation across processes, including manual requests. Drop overlapping ticks without a backlog. A concurrent manual request fails as busy. Keep the heartbeat independent of child I/O and waits. Manual dispatch requires an immutable package and explicit home but not `watch_tick:true`. Automatic dispatch requires the matching tick grant. Both require the same worker grant before any launch. Run `[absolute_entry,"hook","watch.tick"]` with the selected home as working directory. Send one object and close stdin:

```json
{"api":1,"id":"session_learning","hook":"watch.tick","invocation_id":"0123456789abcdef0123456789abcdef","home":"/example/home","observed_at":"2026-12-02T15:04:05Z"}
```

Generate a fresh random 128-bit lowercase hex invocation ID. Times use UTC RFC 3339 at whole seconds. Accept exactly one of these stdout objects and exit 0:

```json
{"api":1,"status":"idle"}
```
```json
{"api":1,"status":"review_requested","run_key":"RUN_SHA256","workspace":"/example/review","prompt":"review","input_ref":"runs/RUN_SHA256/input.json","coordinator":"manager"}
```

The run key is lowercase SHA-256 of the plugin's stable logical job identity, not the invocation ID. For learning, hash UTF-8 compact JSON `[canonical_workspace,since,until]` with UTC window boundaries. Freeze the proposed window and key durably before responding. Reuse them across restarts until reconciliation. `input_ref` must be exactly `runs/<run_key>/input.json`, an existing private regular file beneath plugin state. Disallow links. It contains plugin-owned input, not core launch instructions. The prompt names a manifest asset. Require exact agreement with the grant for prompt, canonical workspace, and coordinator. Reject undeclared fields, shell commands, agent choices, environment, or policy overrides.

Limit wall time to 30 seconds including pipe reads. Limit stdout to 16 KiB and stderr to 8 KiB. Drain both concurrently. On excess, timeout, or cancellation, terminate the process group and reap the child. Any failure, including invalid UTF-8, nonzero status, or trailing non-whitespace, means no launch. Store only phase, time, failure counts, and any valid run key. Never log raw protocol input or diagnostics by default. After failure, wait at least `min(3600, 30 * 2^(failures-1))` seconds before another scheduled attempt. Persist the next eligible time. Success resets backoff. A broken package must not delay other work.

### What core supplies and what it records

For both kinds of tick, supply `JEEVES_PLUGIN_ACTIVITY`, an absolute path to a private invocation snapshot. Write it before spawn and remove it after the invocation. Its complete schema is `{api:1,coordinator_ids:[string],watchdog_ids:[string],beads_digest:string,inbox_digest:string}`. Sort and deduplicate session IDs. Include corroborated coordinator identities and recorded watchdog identities for this home. Hash sorted logical Beads records, not database file times. Hash logical inbox records excluding watchdog senders but including coordinator messages. For each digest use SHA-256 over sorted compact UTF-8 JSON records with recursively sorted object keys and one newline per record. An empty stream hashes zero bytes. Never include inbox bodies, transcript text, or broker tokens in the projection. Unavailable evidence fails the tick and breaks the learning quiet period. Track gaps between successful observations rather than assuming failed polls were quiet.

Learning combines this projection with its own source and live-session evidence. Exclude coordinator and watchdog sessions. Require two hours of unchanged evidence, a reviewed policy digest, a clean approved workspace, and no pending review Bead. A missing or disabled job stays idle. Consume an empty window privately without notifying the manager. Never advance past an unexamined window on error.

Before effects, core locks the authority directory and consults `runs/<run_key>.json` there. The receipt schema is `{api:1,id,digest,run_key,phase,bead,worker_id}`. The last two fields are strings or null. Phases are `intent`, `launched`, `unknown`, and `closed`. Persist intent atomically **before** creating a Bead, group, or tab. Only one owner can dispatch that key, even across upgrades. Make sure that the endpoint is local and the configured worker, workspace, approved persona, prompt, and policy still match admission. Core creates and records the Bead, opens the visible worker through its terminal backend, and records the worker identity. Core supplies intercom and the selected worker's normal permission rules. Include the pinned entry path, private input path, approved persona, and coordinator in the brief as data. Never take a worker argv from the plugin.

Record `launched` only after a durable terminal receipt identifies the worker. Notify the coordinator once by run key. Launch is not review completion. When the tracked work ends, mark `closed`. Effects can survive a failure after intent. Match existing evidence by run key on restart. If evidence does not establish the outcome, record `unknown` and block new launches for that job. Ask the operator to inspect the Bead and terminal. Never replay an ambiguous effect automatically. Core retains the pinned tree through closure. Repeated requests return the recorded receipt without new effects.

For tick processes only, also supply `JEEVES_PLUGIN_RECEIPTS`, a private snapshot directory with one `<run_key>.json` per outstanding or completed request for this ID and home. Expose only the receipt schema above, never writable core authority paths. Refresh before each invocation. Learning reconciles its frozen window first. On `launched` or `closed`, record the window as processed once. On intent or unknown, retain the cursor and stop. No receipt means no proven launch. Keep the frozen key for a retry. Do not count an idle response as a completed review.

## Build, try, and release

Keep first-party sources under `plugins/spring_cleaning/` and `plugins/session_learning/`. Each owns its manifest, assets, entry build, and version. Shared Zig utilities remain internal. Spring declares `inventory` as in the example. Learning declares `extract` with optional home, any role, and command mode. It declares `check` with required home, main role, and `watch.tick` mode. It declares the `review` prompt and the `worker.request` effect.

To build spring inventory from this repository, run `zig build spring-cleaning`. From a local terminal, run `jeeves plugin link zig-out/plugins/spring_cleaning`. To inspect the package without running it, use `jeeves plugin info spring_cleaning --json`. Core does not install this package.

For learning, run `zig build session-learning`. The package appears in `zig-out/plugins/session_learning`. A development link supports `extract`, but not `check`. To try `check`, archive the package contents and install the archive with its SHA-256 pin. Set up `config/plugins/session_learning.json` in the selected home. Use the standalone job's source and policy fields, but choose `initial_since` explicitly. The package does not use `session_label`. Core chooses the terminal group. Use the `worker.request` grant to approve the workspace, worker prompt, coordinator, and persona. Then run `jeeves --home PATH plugin run session_learning check`. This command does not enable a watcher.

To schedule the hook on each main watcher poll, run `jeeves --home PATH plugin enable session_learning watch.tick`. You do not need to restart the watcher. To stop future automatic runs, use `jeeves --home PATH plugin disable session_learning watch.tick`. This does not cancel a run in progress or remove the worker grant. The retry delay starts at the end of a failed run. You can still run the hook manually during that delay.

Use the main coordinator's configured name or the name of an existing deputy. The grant records the worker program and executable. If either changes, review the new worker and enable `worker.request` again. Editing plugin source roots or other domain settings does not revoke the grant. For each launch, core records the original worker state directory, ledger tool, and coordinator event path outside the plugin's receipt snapshot. It adds one `plugin-review-launched` event per run key. On restart, core uses the original paths instead of a new home configuration.

A gap longer than half an extra polling interval (at most 15 minutes between observations) starts a new quiet period. If a window has an ambiguous receipt, inspect the review Bead and terminal before taking further action. Core keeps old package trees even after removal. This lets a worker finish with the extractor that it started with.

Keep a separate shell fixture under `tests/fixtures/plugins/` that uses only this document. For a local smoke test, use the example manifest with an optional-home, any-role command and no skills. Make `bin/inventory` executable with these contents:

```sh
#!/bin/sh
printf '%s: %s\n' "$JEEVES_PLUGIN_ID" "$1"
```

Run `jeeves plugin link ./fixture`, inspect `jeeves plugin info spring_cleaning --json`, then run `jeeves plugin run spring_cleaning inventory`. Expect `spring_cleaning: inventory`. Edit the entry and run it again without installing. Use a synthetic home and direct fixture stdin to exercise a hook without an agent. Never grant a link access to core worker launch.

Publish `<id>-<version>-<os>_<arch>.tar.gz` and `SHA256SUMS` under release tag `<id>-v<version>`. Each line of `SHA256SUMS` is `HEX`, two spaces, the exact basename, and LF. Initial target: `darwin_arm64`. `SOURCE` is a local archive path or `OWNER/REPO@TAG` on GitHub. For a release derive the ID and version from the tag. Require the selected asset, manifest identity, published digest, and operator pin to agree. For a local archive require the pin and manifest. To snapshot a directory, archive it first. Use `link` for editable development. Never clone, build, install prerequisites, or run lifecycle scripts during installation. Matching digests detect corruption, not publisher compromise. Core update never changes plugins.

For a private repository, download the asset with an authenticated GitHub CLI. Then install the file with the digest you verified:

```sh
gh release download "$TAG" --repo "$REPO" --pattern "$ASSET"
jeeves plugin install "./$ASSET" --sha256 "$DIGEST"
```

### Breaking installer and learning cursor handoff

1. Stop the 1.x watcher. Finish active reviews and reconcile outstanding Beads with their terminal receipts.
2. Preserve the old configuration, private cursor, skip records, job evidence, and output. A poll does not prove progress.
3. Run the 2.0 installer. Do not run `jeeves update` from 1.x. Its embedded installer expects three executables. Review any old helpers the installer reports. It does not remove them.
4. Install each desired plugin with `jeeves plugin install SOURCE --sha256 HEX`. Use a digest you reviewed independently. Core updates leave plugins unchanged.
5. Review `config/plugins/session_learning.json`, source roots, workspace, persona, and policy digest. Record an explicit `initial_since` from the last proven processed boundary or a deliberate operator choice. Do not copy grants or replay the old window.
6. Run `jeeves skill status` before `jeeves skill setup`. For the spring guide, run `jeeves skill setup spring_cleaning/spring-clean`. Inspect edited or obsolete loaders separately. Do not overwrite operator prompts.
7. Approve `worker.request` for the selected home. Run `jeeves --home HOME plugin run session_learning check` and reconcile its receipt. If you want automatic reviews, enable `watch.tick` and restart the main watcher.
