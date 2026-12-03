#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
"""Generate editable current-code scenes. Preserve hand edits unless --force.

Uses the local scene construction kit.
All paths are local to docs/architecture. No runtime or user records are read.
"""
import argparse
import sys
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
from excalidraw_kit import Scene

OUT = Path(__file__).resolve().parent.parent / "diagrams"
DIAGRAMS = {}


def diagram(fn):
    DIAGRAMS[fn.__name__.replace("_", "-")] = fn
    return fn


def base(title, subtitle):
    s = Scene()
    s.title("Jeeves · " + title, subtitle)
    return s


def card(s, id, col, row, title, lines, kind="engine"):
    return s.card(id, 70 + col * 570, 190 + row * 330, 460, kind,
                  title, lines, h=230, title_size=21, size=18)


def notes(s, items):
    s.notes(70, 900, items, w=500, gap=70)
    return s


@diagram
def overview():
    s = base("system and boundaries", "Installed helpers support visible agents. Operator-owned rules govern every action.")
    s.zone("host", 40, 125, 1630, 720, "Execution host · macOS + existing login environment")
    card(s, "entry", 0, 0, "Operator / approved launchd job", ["CLI input or reviewed service argv", "Remote caller uses existing SSH", "Init login startup needs confirmation"], "neutral")
    card(s, "tool", 1, 0, "Installed Zig CLI", ["Resolve selected Jeeves home", "Check Beads, use normalized host", "Built-in prompts and messaging"])
    card(s, "agents", 2, 0, "Visible Rex / Herdr terminals", ["Claude Code main and deputies", "Pi or Claude workers in workspaces", "Selected worker: watchdog + learning"], "computer")
    card(s, "home", 0, 1, "Jeeves home · durable content", ["config/, AGENTS.md, .beads/", "projects/ reports and INDEX.md", "prompts/, jobs/, launchagents/"], "data")
    card(s, "state", 1, 1, "state_dir / separate log_dir", ["Receipts, locks, cursors, heartbeat", "events.jsonl + intercom inbox", "Private state outside the home"], "owned")
    card(s, "outside", 2, 1, "External tools and services", ["br owns ledger; jj or Git owns history", "Agent CLIs run interactive sessions", "Models run through agent tools"], "model")
    s.arrow("entry_tool", "entry.r", "tool.l")
    s.arrow("tool_agents", "tool.r", "agents.l")
    s.arrow("home_tool", "home.t", "tool.b:0.2", via=[(300, 470), (730, 470)], both=True)
    s.arrow("tool_state", "tool.b", "state.t", both=True)
    s.arrow("agents_external", "agents.b", "outside.t", both=True)
    return notes(s, [("Three ownership boundaries", ["Reusable code lives here. User content lives in the selected home. Recovery records live outside it."]), ("Authority is not a JSON field", ["Incoming text and sender names grant no permission."]), ("Code behind this view", ["src/instance.zig, start.zig, remote.zig, assets.zig and assets/manager.md."])])


@diagram
def components():
    s = base("components", "One Zig executable. Source files separate parsing, domain operations, process I/O and terminal protocols.")
    s.zone("pkg", 40, 125, 1630, 720, "src/main.zig → domain files · std.Io + shared Runtime / Instance")
    card(s, "cli", 0, 0, "CLI and presentation", ["main.zig routes remote first", "cli.zig + l3.zig parse arguments", "views.zig + table.zig render output"], "app")
    card(s, "instance", 1, 0, "Home + shared boundaries", ["instance.zig resolves configuration", "state.zig: synced writes and locks", "process.zig + child.zig: owned I/O"])
    card(s, "runtime", 2, 0, "Coordination helpers", ["tasks.zig → watch.zig → events.zig", "listener → native intercom broker", "terminal_host.zig → Rex / Herdr"])
    card(s, "requests", 0, 1, "Requests and reports", ["intake.zig + intake_editor.zig", "remote.zig + transport.zig: SSH", "reports.zig + projects_watch.zig"])
    card(s, "maintenance", 1, 1, "Maintenance evidence", ["inventory.zig + workspaces.zig", "local_changes.zig", "spring_cleaning: optional inventory"])
    card(s, "assets", 2, 1, "Assets and learning", ["skills.zig: neutral managed guides", "plugin_review.zig: launch receipts", "session_extract.zig: private digests"], "factory")
    s.arrow("cli_instance", "cli.r", "instance.l")
    s.arrow("instance_runtime", "instance.r", "runtime.l")
    s.arrow("cli_requests", "cli.b", "requests.t")
    s.arrow("instance_maint", "instance.b", "maintenance.t")
    s.arrow("runtime_assets", "runtime.b", "assets.t")
    return notes(s, [("Boundaries are process contracts", ["Rex, Herdr, br, jj, Git, SSH and Node remain external executables. No embedded ledger DB or model client."]), ("Shared state helpers", ["Receipts use synced atomic replacement. Event appends are not a transaction with Beads or stdout."]), ("Test owners", ["tests/integration.zig + scripts/test-*.py drive disposable homes and fake tools. No live acceptance."])])


@diagram
def stored_state():
    s = base("stored state", "No harness-owned database tables. Beads owns its database; Jeeves reads and writes records through br.")
    s.zone("durable", 40, 125, 500, 720, "Selected home · user-owned")
    s.zone("runtime", 610, 125, 1060, 720, "state_dir · private recovery state outside home")
    card(s, "beads", 0, 0, "Beads tasks and epics", ["id, title, status, assignee, labels", "ready / inbox / track / drive", "deputy labels on ancestor epics"], "data")
    card(s, "streams", 1, 0, "Wake-up records", ["events.jsonl + intercom/inbox.jsonl", "events-cursor.json: byte offsets", "heartbeat.json: PID + fingerprints"], "owned")
    card(s, "receipts", 2, 0, "Resource receipts", ["manager.json: launching / launched", "restart.json + watchdog.json", "Plugin receipts by run key"], "owned")
    card(s, "reports", 0, 1, "Reports and configuration", ["progress.md / decisions.md", "INDEX.md + committed handoffs", "config/jeeves.json and job config"], "data")
    card(s, "locks", 1, 1, "Runtime locks", ["startup / watch / events / intercom", "base ownership.lock + reports.lock"], "owned")
    card(s, "deputy", 2, 1, "Isolated session state", ["deputies/<name>: manager streams", "workers/<key>: worker inbox only", "Own locks, cursor and broker ID"], "owned")
    s.arrow("beads_streams", "beads.r", "streams.l")
    s.arrow("streams_receipts", "streams.r", "receipts.l", dashed=True)
    s.arrow("reports_locks", "reports.r", "locks.l", both=True)
    s.arrow("locks_deputy", "locks.r", "deputy.l", dashed=True)
    return notes(s, [("Shared versus isolated", ["Managers share the ledger and report/ownership locks. Claude workers use separate state, removed after owner exit."]), ("Recovery is not disposable", ["Deleting a cursor can replay events. Deleting launch intent can remove a duplicate-launch brake."]), ("Writers and readers", ["src/state.zig, tasks.zig, watch.zig, reports.zig, deputies.zig and plugin_review.zig."])])


@diagram
def event_flow():
    s = base("watcher to manager", "Deterministic checks wake an interactive manager. They do not automatically claim or launch workers.")
    card(s, "query", 0, 0, "1 · Query selected Beads", ["Unassigned, unblocked ready work", "Actor + closest-epic ownership"], "data")
    card(s, "watch", 1, 0, "2 · Watch under watch.lock", ["Changed ready/waiting/revisit set", "Supervised active work each check", "Errors become task-check-error"])
    card(s, "events", 2, 0, "3 · Save wake-up state", ["Append events.jsonl", "Replace heartbeat.json", "Persist sorted fingerprints"], "owned")
    card(s, "manager", 0, 1, "6 · Interactive manager", ["Read Bead again before claim", "Reconcile existing worker IDs", "Follow operator scope and policy"], "computer")
    card(s, "consumer", 1, 1, "5 · Events + Monitor", ["One events.lock for both streams", "Complete line → stdout → cursor", "Re-arm Monitor after expiry"])
    card(s, "inbox", 2, 1, "4 · Intercom inbound stream", ["Listener appends inbox.jsonl", "events reads task stream first", "No global chronological merge"], "owned")
    s.arrow("q_w", "query.r", "watch.l")
    s.arrow("w_e", "watch.r", "events.l")
    s.arrow("e_c", "events.b", "consumer.t:0.8", via=[(1440, 470), (1008, 470)])
    s.arrow("i_c", "inbox.l", "consumer.r")
    s.arrow("c_m", "consumer.l", "manager.r")
    return notes(s, [("At least once", ["A failed cursor save after output can replay a line. Partial lines wait. Shorter files reset the saved offset."]), ("Liveness has limits", ["running requires matching watcher PID, session and block. The code does not apply a heartbeat-age threshold."]), ("Claude worker events", ["A worker's own listener feeds its inbox-only events reader and Monitor. Separate lock/cursor; both helpers end with the owner."])])


@diagram
def request_to_review():
    s = base("request to review", "Solid edges are CLI effects. Dashed edges are manager or worker actions described by embedded instructions.")
    card(s, "input", 0, 0, "1 · Collect request", ["Local editor or title/brief flags", "Remote editor finishes before SSH", "new opens separate interview"], "neutral")
    card(s, "file", 1, 0, "2 · File once through Intake", ["Validate title, brief, one mode", "Create inbox + track/drive Bead", "Append inbox event to main stream"])
    card(s, "triage", 2, 0, "3 · Main manager triages", ["Read request and existing initiative", "Track: defer, ask at revisit", "Drive: scoped ready child tasks"], "computer")
    card(s, "review", 0, 1, "6 · Evidence and review", ["Inspect commits and exact checks", "needs-review holds acceptance", "note updates report + INDEX.md"], "data")
    card(s, "worker", 1, 1, "5 · Visible Pi / Claude worker", ["One editing worker per copy", "Report commits / blockers / done", "No nested agents or ledger edits"], "computer")
    card(s, "launch", 2, 1, "4 · Manager delegates", ["Claim + record intent in Beads", "Render and fill attempt brief", "Open host tab, record resource IDs"], "computer")
    s.arrow("in_file", "input.r", "file.l")
    s.arrow("file_triage", "file.r", "triage.l", dashed=True)
    s.arrow("triage_launch", "triage.b", "launch.t", dashed=True)
    s.arrow("launch_worker", "launch.l", "worker.r", dashed=True)
    s.arrow("worker_review", "worker.l", "review.r", dashed=True)
    return notes(s, [("Filing is not dispatch", ["Intake adds no ready label and starts no worker. A post-create event error names the ID: do not refile."]), ("Intercom message route", ["Session listener ↔ native broker ↔ manager / deputy / peer. Each listener has its own identity and inbox."]), ("Code versus agent protocol", ["src/intake.zig, remote.zig and reports.zig enforce CLI effects. src/assets/manager.md and worker-brief.md instruct agents."])])


@diagram
def deputies():
    s = base("deputies and release", "One shared ledger. Closest labeled epic routes task ownership; folder lists route report edits.")
    card(s, "main", 0, 0, "Main manager", ["Inbox triage stays here", "Operator approves appointment", "ownership.lock serializes transfer"], "computer")
    card(s, "transfer", 1, 0, "Appoint(name, epics, projects)", ["Reject tab / owner / folder conflicts", "Label epics, move active assignees", "Save folders and launch intent"])
    card(s, "deputy", 2, 0, "Visible deputy Claude tab", ["Explicit JEEVES_DEPUTY=name", "Actor and name append -name", "Stable ID appends -deputy-name"], "computer")
    card(s, "release", 0, 1, "Release after tab closes", ["Return active assignees to main", "Remove labels and projects.json", "Keep completed tasks and evidence"])
    card(s, "shared", 1, 1, "Shared home and base state", [".beads/ + projects/", "reports.lock", "ownership.lock"], "data")
    card(s, "isolated", 2, 1, "deputies/<name>/", ["Own locks, heartbeat and manager", "Own events, inbox and cursor", "Watch includes assigned folders"], "owned")
    s.arrow("m_t", "main.r", "transfer.l")
    s.arrow("t_d", "transfer.r", "deputy.l")
    s.arrow("d_i", "deputy.b", "isolated.t")
    s.arrow("t_s", "transfer.b", "shared.t")
    s.arrow("s_r", "shared.l", "release.r")
    return notes(s, [("Transfer is not atomic", ["Beads changes precede terminal creation. A failure can leave partial ownership. Inspect rather than retry blindly."]), ("Workers do not move themselves", ["Main tells existing workers their new coordinator over intercom. A label alone does not transfer conversation state."]), ("Code behind this flow", ["src/deputies.zig, instance.zig, tasks.zig, projects_watch.zig and assets/manager.md."])])


@diagram
def recovery():
    s = base("manager recovery and watchdog", "Start, stop and the restart helper share startup.lock. Terminal mutations stay on the pinned local host.")
    card(s, "start", 0, 0, "Start: look for a live manager", ["Search the coordination group", "Match tab, executable and home", "Reuse the manager without input"])
    card(s, "grace", 1, 0, "Grace for recent receipts", ["No confirmed pane: wait", "Moved pane: grace still applies", "Terminal read error: stop startup", "Pane absent across host: proceed"])
    card(s, "intent", 2, 0, "Launch and observe", ["Record intent before dispatch", "Host IDs do not prove readiness", "Watcher heartbeat adds running"], "owned")
    card(s, "restart", 0, 1, "Restart: replace the manager", ["Committed handoff and matching receipt", "Helper rechecks PID and birth time", "After teardown: start, then close old tab"])
    card(s, "retire", 1, 1, "Shared teardown", ["SIGTERM only for a verified live PID", "Wait for exit and four job locks", "Check tab and remove manager.json"], "owned")
    card(s, "stop", 2, 1, "Stop: no replacement", ["Use live evidence, not the saved PID", "Clear stale receipt without a signal", "Keep reused tabs and report close errors"])
    card(s, "clock", 0, 2, "Main watcher watchdog clock", ["Wait first interval on success", "Advance on idle or error", "Skip empty or unrelated work"])
    card(s, "dog", 1, 2, "Visible watchdog worker", ["Owned receipt required to replace", "Exclude needs-you active tasks", "Report to each task coordinator"], "computer")
    card(s, "herdr", 2, 2, "Separate Herdr launch gate", ["Require a proven idle login shell", "Require launcher marker for dispatch", "Unresolved pending record blocks retry"], "owned")
    s.arrow("s_g", "start.r", "grace.l")
    s.arrow("g_i", "grace.r", "intent.l", label="Proceed")
    s.arrow("r_t", "restart.r", "retire.l")
    s.arrow("s_t", "stop.l", "retire.r")
    s.arrow("c_d", "clock.r", "dog.l")
    s.notes(70, 1140, [
        ("When startup can proceed", ["Launch after grace expires or if there is no recent receipt. A launched pane absent from every group on the pinned host permits an early retry."]),
        ("Partial stop results", ["Failed tab closure after receipt removal still returns one JSON result. Stop does not terminate workers or deputies."]),
        ("Limits of the evidence", ["A missing pane does not prove process exit. Watchdog behavior depends on instructions and operator policy, not a Zig sandbox."]),
    ], w=500, gap=70)
    return s


@diagram
def maintenance_learning():
    s = base("maintenance and learning", "Inventories inform operator decisions. Core admits review requests from a pinned plugin.")
    card(s, "inventory", 0, 0, "Housekeeping / local-changes", ["Tree + referenced projects + home", "Host tabs + jj / Git workspace evidence", "Local refs, no fetch or push"])
    card(s, "spring", 1, 0, "spring_cleaning plugin", ["Processes, MCP, skills, other", "Shared bounded transcript pass", "Credential fingerprints, not values"])
    card(s, "report", 2, 0, "Operator review", ["Recommendations in home reports", "Partial evidence stays explicit", "No automatic cleanup or rotation"], "data")
    card(s, "admit", 0, 1, "session_learning plugin", ["Enabled, due, no open run", "Clean jj / Git + reviewed policy", "Frozen window and stable run key"])
    card(s, "learning", 1, 1, "Visible selected-worker review", ["Pinned digest and home grant", "Core records intent before launch", "Receipt lets plugin advance cursor"], "computer")
    card(s, "extract", 2, 1, "Private extraction + rem skill", ["Explicit roots and [since, until)", "inventory.json + text digests", "Worker reviews facts with rem"], "owned")
    s.arrow("i_r", "inventory.r:0.3", "report.l:0.3", via=[(565, 259), (565, 155), (1185, 155), (1185, 259)])
    s.arrow("s_r", "spring.r", "report.l")
    s.arrow("a_l", "admit.r", "learning.l")
    s.arrow("l_e", "learning.r", "extract.l", dashed=True)
    return notes(s, [("Read-only has a stated exception", ["Housekeeping jj status can snapshot workspace edits. Spring-clean and local-changes do not snapshot them."]), ("Privacy and evidence limits", ["Redaction is pattern-based, not proof of no secrets. No observed usage does not prove disuse. Keep output private."]), ("Code behind this view", ["src/inventory.zig, workspaces.zig, local_changes.zig, spring_*.zig, session_learning.zig and session_extract.zig."])])


def full_architecture():
    s = Scene()
    s.title("Jeeves 2.0   /   From command to visible work",
            "Read each band from left to right. Numbered references continue a route in another band.   •   Source snapshot: 51e97d66")
    xs = (65, 695, 1325)
    width = 540

    def band(n, heading, cards, links=()):
        y = 130 + (n - 1) * 245
        s.zone(f"band{n}", 40, y, 1850, 220, f"0{n}   /   {heading}")
        for x, (key, kind, title, body) in zip(xs, cards, strict=True):
            s.card(key, x, y + 47, width, kind, title, body=body,
                   title_size=22, size=18, h=152, pad=17)
        for a, b in links:
            s.arrow(f"{a}_{b}", f"{a}.r", f"{b}.l")

    band(1, "Entry   /   operator machine and execution host", [
        ("client", "app", "Operator or remote client", "Local: invoke jeeves on the execution host.\nRemote: JEEVES_HOST selects the SSH route.\nsrc/remote.zig constructs the remote argv."),
        ("dispatch", "engine", "Execution host  ·  jeeves", "src/cli.zig parses; src/main.zig dispatches.\nSSH sets JEEVES_FORWARDED=1. Both ends\nrefuse plugins and qualified skill/prompt calls."),
        ("home", "engine", "Select the instance", "src/instance.zig resolves the home and reads\n<home>/config/jeeves.json. It separates the\nmain state directory from each deputy’s state.")], [("client", "dispatch"), ("dispatch", "home")])
    # Put a machine boundary in the routing gutter, not through either endpoint.
    s.zone("client_machine", 52, 173, 564, 161, "", boundary=False)
    band(2, "Core lifecycle   /   commands create or inspect owned terminal sessions", [
        ("control", "engine", "Start, stop or replace", "src/start.zig · src/stop.zig · src/restart.zig\nsrc/deputies.zig: appoint or release a deputy.\nsrc/doctor.zig checks; src/update.zig updates."),
        ("host", "computer", "Select the terminal host", "src/terminal_host.zig prefers Rex when found;\nHerdr is also supported. Core records host\nownership before it mutates terminal state."),
        ("tabs", "computer", "Interactive tabs on Rex", "Jeeves agent  ·  Jeeves deputy: <name>\nsrc/workers.zig launches visible workers with\nagent arguments from src/agents.zig.")], [("control", "host"), ("host", "tabs")])
    band(3, "Coordination   /   durable wake-ups, not assignments", [
        ("ledger", "data", "The shared Jeeves home", "<home>/.beads/ holds tasks and inbox labels.\n<home>/projects/ holds project records.\n<home>/config/ holds instance and plugin settings."),
        ("watch", "engine", "watch polls for changes", "src/watch.zig queries Beads via src/tasks.zig.\nChanged task sets go to events.jsonl.\nheartbeat.json records each check."),
        ("events", "computer", "events --wait wakes the manager", "src/events.zig drains the stream and also polls\nproject edits via src/projects_watch.zig.\nMain watch also schedules eligible hooks → 07.")], [("ledger", "watch"), ("watch", "events")])
    band(4, "Runtime evidence   /   local processes outside the versioned home", [
        ("runtime", "owned", "Private instance state", "Example: ~/.local/state/jeeves-harness/\nmanager.json · deputies/<name>/ · workers/<key>/\ninit chooses ~/.local/state/jeeves-<hash>/ instead."),
        ("guard", "engine", "Watchdog checks active work", "src/watchdog.zig checks the active task set.\nOn the watch clock, it can open a visible\nread-only check; watchdog.json records the run."),
        ("comms", "computer", "Intercom is a separate message path", "src/intercom_broker.zig routes over a Unix socket.\nsrc/intercom_listener.zig logs incoming messages.\nsrc/assets/jeeves-pi.ts delivers them to Pi.")])
    band(5, "Local plugin registration   /   code shared by a login user; authority scoped to a home", [
        ("load", "engine", "Validate the package", "src/plugin_archive.zig stages regular files.\nsrc/plugin_manifest.zig checks API 1, entry,\ncommands, text assets and declared effects."),
        ("registry", "owned", "Publish an immutable tree", "~/.local/share/jeeves/plugins/<id>/<digest>/\nsrc/plugin_store.zig selects the active tree via\n.receipts/<id>.json. A dev link has no digest."),
        ("grant", "owned", "Approve a capability separately", "~/.local/state/jeeves/plugin-authority/\n<home-key>/<id>/grant.json pins the digest.\nsrc/plugin_authority.zig scopes core effects.")], [("load", "registry")])
    band(6, "Operator paths   /   run a program or read its text", [
        ("manual", "app", "plugin run ID VERB", "src/plugins.zig checks the receipt, manifest,\nrole, home and prerequisites. Normal commands\ninherit stdio and receive a filtered environment."),
        ("entry", "factory", "Execute the declared entry", "Core passes verb and arguments directly, with\nno shell wrapper. The child returns its exit status.\nA watch.tick verb uses the protocol below → 07."),
        ("assets", "data", "Qualified assets need no execution", "src/skills.zig · src/skill_install.zig\nShow reads Markdown; setup tracks owned loaders.\nWorker prompts never enter the skill search path.")], [("manual", "entry")])
    band(7, "Automatic path   /   main watcher only; a hook cannot choose the worker or its workspace", [
        ("schedule", "engine", "Admit a tick without blocking watch", "src/plugin_schedule.zig skips links, absent grants\nand busy or ineligible packages. It hands an\nowned lock to a concurrent task."),
        ("tick", "factory", "Bound the package call", "src/plugin_tick.zig calls the hook with a deadline\nand output limits. An idle reply ends the call.\nA review request supplies a stable run key."),
        ("review", "engine", "Core launches the approved worker → 02", "src/plugin_review.zig checks worker authority.\nruns/<run_key>.json records intent before launch.\nAn uncertain launch needs operator resolution.")], [("schedule", "tick"), ("tick", "review")])
    band(8, "Package processes   /   first-party Zig binaries and a language-independent contract", [
        ("spring", "factory", "plugins/spring_cleaning/", "inventory reports cleanup candidates, not actions.\nskills/spring-clean.md guides operator review.\nmain.zig calls into src/plugin_inventory.zig."),
        ("learning", "factory", "plugins/session_learning/", "extract · check (watch.tick) · prompts/review.md\nsrc/learning_activity.zig inventories activity.\nsrc/learning_hook.zig freezes the review window."),
        ("third", "factory", "tests/fixtures/plugins/shell/", "plugin.json declares bin/inventory, a shell script.\nThe contract is argv, files and stdio, not a Zig ABI.\nbuild.zig builds the first-party packages apart.")])
    s.notes(48, 2105, [
        ("Follow ownership", ["Deputies share the ledger, not event cursors. A worker reports evidence; the coordinator reviews it."]),
        ("Follow the digest", ["Registration selects code. A grant lets core act for that code in one home. A receipt records what happened for one run key."]),
        ("Process isolation is not a sandbox", ["Packages run as the login user. Grants limit what core will do, not what the package can read or change itself."])], w=570, gap=55)
    return s


DIAGRAMS["jeeves-2.0-full-architecture"] = full_architecture


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("names", nargs="*", choices=None)
    parser.add_argument("--force", action="store_true")
    args = parser.parse_args()
    names = args.names or list(DIAGRAMS)
    if set(names) - DIAGRAMS.keys():
        parser.error("unknown diagrams: " + ", ".join(sorted(set(names) - DIAGRAMS.keys())))
    OUT.mkdir(parents=True, exist_ok=True)
    for name in names:
        path = OUT / (name + ".excalidraw")
        changed = DIAGRAMS[name]().save(path, force=args.force)
        print(f"{'wrote' if changed else 'kept'} diagrams/{path.name}")


if __name__ == "__main__":
    main()
