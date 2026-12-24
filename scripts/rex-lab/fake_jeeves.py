#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
"""Answer the cockpit's Jeeves commands with synthetic data.

The lab points the cockpit plugin at this file instead of a real jeeves
binary. Nothing here reads or changes a Jeeves home. Write commands return
a success receipt and change only the lab state file beside the socket.
"""
import hashlib
import json
import os
import sys
import time

ARGS = sys.argv[1:]
HOME = ARGS[ARGS.index("--home") + 1] if "--home" in ARGS else "."
STATE = os.path.join(HOME, "lab-state.json")
REV = "0123456789abcdef" * 4


def load():
    try:
        with open(STATE, encoding="utf-8") as handle:
            return json.load(handle)
    except (OSError, ValueError):
        return {"closed": [], "cleaned": [], "read": [], "gone": [], "refused": [], "stopped": []}


def save(state):
    with open(STATE, "w", encoding="utf-8") as handle:
        json.dump(state, handle)


def reply(**fields):
    print(json.dumps(dict(fields, status="ok", schema=1)))
    sys.exit(0)


def host():
    # live.py records the host of the private server. Without it, no worker is on the board's host.
    try:
        with open(os.path.join(HOME, "lab-host"), encoding="utf-8") as handle:
            return handle.read()
    except OSError:
        return "lab"


def worker(name, task, state, live="running", agent="pi", age=20, suspect=""):
    return {"name": name, "role": "worker", "task_id": task, "agent": agent, "backend": "rex",
            "live": live, "attention_state": state, "phase": "attached", "pid": 4200 + len(name),
            "model": "example-model", "coordinator": "Jeeves", "cwd": HOME + "/src/" + name,
            "host_id": "elsewhere" if name == "pi-lumen-preview" else host(), "session_id": "session:lab", "window_id": "window:lab",
            "block_id": "block:" + name, "generation": 1, "agent_session_id": "agent:" + name,
            "suspect": suspect, "progress_age": age}


def task(tid, title, project, groups, status="open", labels=()):
    return {"id": tid, "title": title, "project": project, "groups": list(groups), "status": status,
            "labels": list(labels), "owner": "operator", "assignee": "jeeves", "coordinator": "Jeeves",
            "updated_at": "2026-12-24T06:00:00Z"}


TASKS = [
    task("lab-101", "Decide the retry budget for the import queue", "atlas", ["needs-you", "active"]),
    task("lab-102", "Choose a name for the new export command", "quill", ["needs-you"]),
    # A longer ID and a longer project name. Neither can match lab-101 or atlas.
    task("lab-1010", "Pick the jitter for the retry timer", "atlas-int", ["needs-you"]),
    task("lab-110", "Search index rebuild after schema change", "atlas", ["active"]),
    task("lab-111", "Port the tide tables to the new parser", "harbor", ["active"]),
    task("lab-112", "Render dimmed frames in the preview pane", "lumen", ["active"]),
    task("lab-120", "Review: cache invalidation for the map tiles", "harbor", ["needs-review"]),
    task("lab-121", "Review: keyboard help overlay copy", "quill", ["needs-review"]),
    task("lab-130", "Flaky upload test on slow disks", "atlas", ["active"]),
    task("lab-140", "Write the onboarding checklist", "lumen", ["ready"]),
    task("lab-141", "Trim the nightly report to one page", "quill", ["ready"]),
    task("lab-150", "Archive last quarter's research notes", "harbor", [], status="parked"),
]
DETAIL = {
    "lab-101": ("The import queue retries forever today. Pick a budget.\n\n"
                "- **Option A**: 3 retries, then park the job.\n"
                "- **Option B**: 10 retries with backoff, then alert.\n\n"
                "NEEDS YOU: the worker waits for this answer. See https://example.com/retry-budget"),
    "lab-120": "Tiles now carry a content hash. `make test` passes. Evidence is in the project files.",
}


def overview():
    state = load()
    # The picture changes every ten seconds, so the cards and sparklines move.
    phase = int(time.time() // 10) % 6
    tasks = [t for t in TASKS if t["id"] not in state["closed"]]
    workers = [
        worker("pi-atlas-search", "lab-110", "working", age=4 + phase),
        worker("claude-harbor-tides", "lab-111", "working", agent="claude", age=30),
        worker("pi-lumen-preview", "lab-112", "working" if phase < 4 else "suspect",
               age=40 + 200 * phase, suspect="" if phase < 4 else "no progress for 12 minutes"),
        worker("pi-atlas-import", "lab-101", "needs_you", age=90),
        worker("pi-atlas-upload", "lab-130", "failed" if phase % 3 == 2 else "working", live="running"),
    ]
    if phase >= 2:
        workers.append(worker("claude-quill-help", "lab-121", "needs_review", live="stopped", agent="claude"))
    workers = [w for w in workers if w["name"] not in state.get("stopped", [])]
    manager = dict(worker("Jeeves", "", "working"), role="manager")
    del manager["task_id"]
    return {"tasks": tasks, "workers": workers, "warnings": [], "observed_at": "now",
            "health": {"manager": "running", "running": 3 + phase % 2, "deputies": 4, "unknown": 0},
            "coordinators": [manager]}


PROJECTS = [
    {"project": "atlas", "title": "Atlas search", "unread": 4, "decisions": 1, "needs_you": 2},
    {"project": "atlas-int", "title": "Atlas integration", "unread": 1, "decisions": 0, "needs_you": 1},
    {"project": "harbor", "title": "Harbor tides", "unread": 2, "decisions": 0, "needs_you": 0},
    {"project": "lumen", "title": "Lumen preview", "unread": 0, "decisions": 2, "needs_you": 0},
    {"project": "quill", "title": "Quill reports", "unread": 1, "decisions": 0, "needs_you": 1},
    {"project": "orchard", "title": "Orchard", "unread": 0, "decisions": 0, "needs_you": 0},
]
NEWS = {"atlas": "Index rebuild is 80% done", "harbor": "Parser port passed review",
        "lumen": "Two layout decisions recorded", "quill": "Export command needs a name"}


def entry(project, kind, n, text, needs_you=False, section="unread"):
    # A real entry ID is a SHA-256 in hexadecimal. --entry accepts nothing else.
    ident = hashlib.sha256(("%s-%s-%d" % (project, kind, n)).encode()).hexdigest()
    return {"project": project, "kind": kind, "id": ident, "revision": REV,
            "section": section, "needs_you": needs_you, "text": text}


def entries(project):
    return [
        entry(project, "progress", 1, "- **2026-12-24** **Shipped the first cut**\n  The new path is behind a flag."
              "\n  ### What changed\n  - Faster cold start\n  - `--dry-run` prints the plan\n"
              "  See [the notes](https://example.com/notes) for numbers." +
              {"atlas": "\n  NEEDS YOU: approve lab-101.", "atlas-int": "\n  NEEDS YOU: approve lab-1010."}.get(project, ""),
              needs_you=project.startswith("atlas")),
        entry(project, "progress", 2, "- **2026-12-23** Measured the baseline\n  > Median 420 ms, p95 1.9 s"),
        entry(project, "decisions", 1, "- **2026-12-22** **Keep one config file**\n  No per-user overrides."),
    ]


REPOS = [
    {"name": "atlas", "vcs": "jj", "ahead": 3, "subject": "feat(search): rebuild the index in the background"},
    {"name": "harbor", "vcs": "git", "ahead": 1, "subject": "fix(tides): read the new station format"},
    {"name": "lumen", "vcs": "jj", "ahead": 12, "subject": "refactor(preview): split the frame cache"},
    {"name": "quill", "vcs": "git", "ahead": 0, "subject": ""},
]


def repositories():
    out = []
    for r in REPOS:
        path = HOME + "/src/" + r["name"]
        commits = [{"id": "%07x" % (0xabc1230 + n), "subject": r["subject"] if n == 0 else "chore: tidy step %d" % n}
                   for n in range(min(r["ahead"], 4))]
        push = {"remote": "", "url": "", "bookmark": "", "ref": "", "commit": "", "local_commit": "", "remote_commit": "",
                "head": "", "move": False, "count": 0,
                "reason": "Nothing to push." if r["ahead"] == 0 else "No remote. Press o to add one."}
        tip, base = "abc1230".ljust(40, "0"), "abc1200".ljust(40, "0")
        plan = {"remote": "origin", "url": "git@example.invalid:demo/%s.git" % r["name"], "bookmark": "main",
                "ref": "refs/heads/main", "commit": tip, "remote_commit": base, "reason": ""}
        if r["name"] == "atlas":
            push = dict(plan, local_commit=base, head="@-", move=True, count=2)
        if r["name"] == "harbor":
            push = dict(plan, local_commit=tip, head="HEAD", move=False, count=1)
        out.append({"repo": path, "path": path, "vcs": r["vcs"], "ahead_count": r["ahead"], "commits": commits,
                    "error": "", "remote": r["name"] != "lumen", "push": push})
    return out


def housekeeping():
    state = load()
    items = [
        {"kind": "tab", "summary": "Finished: tide parser tests", "status": "idle", "path": "", "id": "window:idle-1",
         "session": "jeeves", "program": "fish", "safe_actions": ["close-tab"], "reason": ""},
        {"kind": "tab", "summary": "pi-atlas-search", "status": "active", "path": "", "id": "window:busy-1",
         "session": "jeeves", "program": "pi", "safe_actions": [], "reason": "running agent"},
        {"kind": "session", "summary": "scratch", "status": "empty", "path": "", "id": "session:empty-1",
         "safe_actions": ["kill-session"], "reason": ""},
        {"kind": "workspace", "summary": "harbor.tides-port", "status": "landed", "path": HOME + "/src/harbor.tides-port",
         "id": HOME + "/src/harbor.tides-port", "repository": HOME + "/src/harbor", "open_beads": 0,
         "safe_actions": ["trash-workspace"], "reason": ""},
        {"kind": "workspace", "summary": "atlas.import", "status": "dirty", "path": HOME + "/src/atlas.import",
         "id": HOME + "/src/atlas.import", "repository": HOME + "/src/atlas", "open_beads": 1,
         "safe_actions": [], "reason": "uncommitted edits"},
        {"kind": "workspace", "summary": "lumen.old-preview", "status": "missing", "path": HOME + "/src/lumen.old-preview",
         "id": HOME + "/src/lumen.old-preview", "repository": HOME + "/src/lumen", "open_beads": 0,
         "safe_actions": ["forget-workspace"], "reason": ""},
    ]
    # Forgotten folders beside a landed workspace. The Trash refuses the locked folder one time.
    for name in ("harbor.v3-mailbox", "harbor.v3-probes", "harbor.v3-locked"):
        path = HOME + "/src/" + name
        items.append({"kind": "workspace", "summary": name, "status": "forgotten", "path": path, "id": path,
                      "repository": HOME + "/src/harbor", "open_beads": 0, "safe_actions": ["trash-workspace"], "reason": ""})
    return [x for x in items if x["id"] not in state["cleaned"]]


def main():
    cmd = [a for a in ARGS[:ARGS.index("--home")]] if "--home" in ARGS else ARGS
    state = load()
    name = cmd[0] if cmd else ""
    if name == "projects":
        index = "\n".join("| %s | [progress](%s/progress.md) | %s |" % (p, p, n) for p, n in NEWS.items())
        projects = [dict(p, documents=["progress", "decisions"]) for p in PROJECTS]
        for p in projects:
            if p["project"] in state["read"]:
                p.update(unread=0, decisions=0, needs_you=0)
        reply(projects=projects, index={"text": index})
    if name == "overview":
        reply(**overview())
    if name == "tasks" and cmd[1] == "detail":
        found = next((t for t in TASKS if t["id"] == cmd[2]), None)
        if not found:
            sys.exit(1)
        comments = [{"author": "pi-worker", "created_at": "2026-12-24T05:40:00Z",
                     "text": DETAIL.get(cmd[2], "Work is under way. No blockers.")}]
        reply(task=dict(found, description="Synthetic lab task. Nothing here is real.", comments=comments),
              revision=REV, coordinator="Jeeves")
    if name == "tasks" and cmd[1] == "close":
        state["closed"].append(cmd[2])
        save(state)
        reply(id=cmd[2], result="closed")
    if name == "worker" and cmd[1] == "stop":
        # As in Jeeves, a changed foreground process refuses the stop. The lab refuses this worker every time.
        # The board names the exact worker that its sheet showed, as worker(NAME, TASK) builds it.
        flags = dict(zip(cmd[3:11:2], cmd[4:11:2]))
        assert flags.pop("--expect-task").startswith("lab-") and flags == {
            "--expect-generation": "1", "--expect-agent-session": "agent:" + cmd[2], "--expect-block": "block:" + cmd[2]}, cmd
        if cmd[2] == "pi-atlas-upload":
            print(json.dumps({"status": "runtime_error", "message": "worker foreground changed; refusing signal"}))
            sys.exit(1)
        state["stopped"] = state.get("stopped", []) + [cmd[2]]
        save(state)
        reply(name=cmd[2], phase="stopped", tab_closed=True, note="Terminated the worker and removed its receipt.")
    if name == "tasks" and cmd[1] == "reply":
        reply(result="saved", notification="queued", coordinator="Jeeves", entry_id=cmd[2])
    if name == "local-changes" and len(cmd) > 1 and cmd[1] == "diff":
        reply(path=cmd[2], summary="src/main.zig   | 42 ++++++---\nsrc/index.zig  | 118 +++++++++++++\n2 files changed")
    if name == "local-changes":
        reply(repositories=repositories())
    if name == "housekeeping" and len(cmd) > 1 and cmd[1] == "act":
        kind, target = cmd[cmd.index("--kind") + 1], cmd[cmd.index("--target") + 1]
        if target.endswith("-locked") and target not in state.setdefault("refused", []):
            state["refused"].append(target)
            save(state)
            print(json.dumps({"status": "runtime_error", "message": "cannot move %s to %s/.Trash (permission denied); "
                              "folder left in place, jj forget ran: false" % (target, HOME)}))
            sys.exit(1)
        state["cleaned"].append(target)
        save(state)
        forgot = kind == "forget-workspace" or "--expect" in cmd and cmd[cmd.index("--expect") + 1] == "landed"
        reply(action=kind, target=target, forgot=forgot,
              destination="/lab/Trash/item" if kind == "trash-workspace" else "")
    if name == "housekeeping":
        reply(items=housekeeping(), errors=[])
    gone = state.get("gone", [])
    if name == "unread" and "--entry" in cmd:
        # One entry by ID, from progress or decisions. A replied or read entry has left Unread.
        wanted = cmd[cmd.index("--entry") + 1]
        reply(entries=[e for p in PROJECTS for e in entries(p["project"]) if e["id"] == wanted and wanted not in gone])
    if name == "unread":
        rows = [e for p in PROJECTS for e in entries(p["project"])[:1] if p["unread"] and p["project"] not in state["read"]]
        rows = [e for e in rows if e["id"] not in gone]
        if len(cmd) > 1 and not cmd[1].startswith("--"):
            rows = [e for e in rows if e["project"] == cmd[1]]
        if "--needs-you" in cmd:
            rows = [e for e in rows if e["needs_you"]]
        if "--task" in cmd:
            # The lab entries end with the task ID, so a whole-word test is enough here.
            rows = [e for e in rows if e["text"].endswith(" " + cmd[cmd.index("--task") + 1] + ".")]
        reply(entries=rows)
    if name == "report" and cmd[1] in ("mark-read", "reply"):
        # As in Jeeves, a reply marks an unread entry read. The entry then leaves the Unread lists.
        ident = cmd[cmd.index("--entry") + 1]
        state["gone"] = gone + [ident]
        save(state)
        reply(result="moved" if cmd[1] == "mark-read" else "saved", notification="pending", revision=REV,
              entry_id=ident, marked_read=cmd[1] == "reply", remaining=0)
    if name == "report":
        rows = [e for e in entries(cmd[1]) if e["kind"] == cmd[2]]
        if cmd[1] in state["read"]:
            reply(document={}, unread=[], log=[dict(e, section="log") for e in rows])
        reply(document={}, unread=[e for e in rows if e["id"] not in gone],
              log=[dict(e, section="log") for e in rows if e["id"] in gone] +
                  [entry(cmd[1], cmd[2], 9, "- **2026-12-01** Older note", section="log")])
    if name == "read":
        if len(cmd) > 1 and not cmd[1].startswith("--"):
            state["read"].append(cmd[1])
            save(state)
        reply(archived=3, dry_run=False)
    if name == "artifacts":
        reply(items=[{"id": "progress", "project": cmd[1], "source": "report", "path": "progress.md", "bytes": 2048,
                      "revision": REV, "media": "text/plain"},
                     {"id": "bench", "project": cmd[1], "source": "research", "path": "research/bench.md",
                      "bytes": 9000, "revision": REV, "media": "text/plain"}])
    print(json.dumps({"status": "runtime_error", "schema": 1, "message": "The lab has no data for: " + " ".join(cmd)}))
    sys.exit(1)


main()
