#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
"""Synthetic terminal transport. Never contacts Rex or starts a model."""
import fcntl
import json
import os
from pathlib import Path
import subprocess
import sys

path = Path(os.environ["JEEVES_TEST_REX"])
# Jeeves calls Rex from several threads. Each call reads and rewrites the
# state, so hold a lock until this process exits.
turn = open(f"{path}.lock", "w")
fcntl.flock(turn, fcntl.LOCK_EX)
s = json.loads(path.read_text())
assert not any(k.startswith("PI_INTERCOM_") or k in ("PI_SESSION_ID", "PI_SESSION_FILE", "PI_PARENT_SESSION_ID", "CLAUDECODE", "JEEVES_DEPUTY") for k in os.environ), "identity leaked to Rex"
autostart, *args = sys.argv[1:]
assert autostart in ("--autostart=true", "--autostart=false")
assert args[0] == "whoami" or autostart == "--autostart=false", "read-only operations must not start a server"
s.setdefault("calls", []).append(args)
if args[0] == "-S":
    assert args[1] == s.get("endpoint", "unix:///synthetic.sock")
    args = args[2:]
sessions = s.setdefault("sessions", {})
processes = s.setdefault("processes", {})


def value(flag):
    return args[args.index(flag) + 1]


def create(sid, label):
    n = len(processes) + 1
    bid, wid = f"block:{n}", f"window:{n}"
    cwd = value("-c")
    sessions[sid]["windows"].append(dict(window_id=wid, label=label, layers=[dict(blocks=[dict(block_id=bid)])]))
    processes[bid] = dict(foreground=dict(pid=os.getppid(), argv0=s.get("launch_argv0", "claude"), cwd=cwd))
    if "--append-system-prompt" in args or "--claim" in args:
        s["intent_at_creation"] = json.loads(Path(os.environ["JEEVES_TEST_RECEIPT"]).read_text())
    if s.get("execute_payload"):
        env = dict(os.environ, PI_SESSION_ID="stale-server", CLAUDECODE="1", PI_INTERCOM_PARENT="stale")
        result = subprocess.run(args[args.index("--") + 1:], cwd=cwd, env=env, capture_output=True, check=True)
        s["payload_output"] = result.stdout.decode()
    return wid, bid


command = args[0]
if command == "whoami":
    if s.get('offline'):
        path.write_text(json.dumps(s))
        sys.exit('no local Rex server running')
    out = dict(endpoint=s.get("endpoint", "unix:///synthetic.sock"))
elif args[:2] == ["block", "inspect"]:
    out = dict(session_id=next(sid for sid, session in sessions.items()
                               for w in session["windows"] for layer in w["layers"]
                               for b in layer["blocks"] if b["block_id"] == args[2]))
elif command == "ls":
    out = dict(sessions=[dict(session_id=id, label=v["label"]) for id, v in sessions.items()])
elif command == "kill":
    assert not sessions[args[-1]]["windows"]
    del sessions[args[-1]]
    out = {}
elif command == "api":
    assert args[1] == "call"
    method, params = args[2], json.loads(args[3])
    if method == "server.status":
        out = dict(host_id="local", plugins=s.get('plugins', []))
    elif method == 'server.config_reload':
        out = dict(generation=2, diagnostics=s.get('diagnostics', []))
    elif method == 'server.plugin_restart':
        if s.get('restart_error'):
            path.write_text(json.dumps(s))
            sys.exit(s['restart_error'])
        out = {}
    elif method == "block_creator.list":
        out = dict(creators=s.get("creators", []))
    elif method == "session.new_window":
        assert params["layout"]["block"]["label"].strip()
        out = dict(window_id="new-tab", block_ids=["new-board"])
    elif method == "client.list":
        out = dict(clients=[dict(client_id="first"), dict(client_id="second")])
    elif method == "client.inspect":
        out = dict(actions=[dict(name="session.select")])
    elif method == "client.perform":
        out = dict(performed_by=params["client_id"])
    elif method == "session.set_block_label":
        window, = [w for w in sessions[params["session_id"]]["windows"]
                   if w["layers"][0]["blocks"][0]["block_id"] == params["block_id"]]
        assert window["label"] == params["label"] and params["label"].strip()
        window["layers"][0]["blocks"][0]["label"] = params["label"]
        out = {}
    elif method == "block.method":
        # A board answers summary with its decision title. An unknown block fails.
        out = s.get("boards", {}).get(params["block_id"], {}).get(params["method"])
        # A list answers one call after another, for a board that changes between two calls.
        if isinstance(out, list):
            out = out.pop(0) if out else None
        if out is None:
            path.write_text(json.dumps(s))
            sys.exit("synthetic method refusal")
    elif method in ("session.focus_block", "session.set_window_label"):
        out = {}
    elif method == "session.view":
        sid = params["session_id"]
        out = dict(sessions[sid], revision=35, session_id=sid)
        for window in out["windows"]:
            for layer in window["layers"]:
                for block in layer["blocks"]:
                    block.setdefault("creator_name", "com.superlogical.terminal")
                    block.setdefault("flavor", "com.superlogical.terminal.shell")
                    block.setdefault("host_id", "local")
        out = s.get("view", out)
    elif method == "block.close":
        windows = sessions[params["session_id"]]["windows"]
        window, = windows
        assert window["layers"][0]["blocks"][0]["block_id"] == params["block_id"]
        windows.clear()
        out = {}
    elif method == "session.list_blocks":
        out = s.get("list_blocks", dict(blocks=s.get("detached", [])))
    elif method in ("com.superlogical.terminal.process", "com.superlogical.terminal.title"):
        bid = params["block_id"]
        assert params["session_id"] in sessions and bid
        if bid in s.get("fail_process", []):
            path.write_text(json.dumps(s))
            sys.exit("synthetic process failure")
        out = dict(title="Shell") if method.endswith(".title") else processes[bid]
    else:
        raise AssertionError(args)
elif command == "new":
    sid = f"session:{len(sessions) + 1}"
    sessions[sid] = dict(label=args[1], windows=[])
    wid, bid = create(sid, value("--window"))
    out = dict(session_id=sid, initial_windows=[dict(block_ids=[bid, "block:unexpected"] if s.get("extra_pane") else [bid])])
elif command == "window":
    wid, bid = create(value("-s"), args[4])
    out = dict(window_id=wid, block_ids=[bid])
else:
    raise AssertionError(args)
if s.get("fail_after_create") and command in ("new", "window"):
    s["fail_after_create"] = False
    path.write_text(json.dumps(s))
    print("simulated transport error after creation", file=sys.stderr)
    sys.exit(1)
if s.get("omit_created_ids") and command in ("new", "window"):
    out = {}
path.write_text(json.dumps(s))
if s.get("process_marks") and args[:2] == ["api", "call"] and args[2].endswith(".process"):
    # A pane probe waits for a second probe. A serial inventory never satisfies it.
    import time
    turn.close()
    marks = Path(s["process_marks"])
    (marks / params["block_id"]).touch()
    deadline = time.time() + 10
    while len(list(marks.iterdir())) < 2:
        if time.time() > deadline:
            sys.exit("no concurrent pane probe")
        time.sleep(0.01)
print(json.dumps(out))
