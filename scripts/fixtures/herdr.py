#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
"""Synthetic launch transport. Runs only the test's local no-op payload."""
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys

group, op, *args = sys.argv[1:]
workspace = dict(workspace_id="ws-A", label="Jeeves")
state = Path(os.environ["JEEVES_TEST_TABS"])
tabs = json.loads(state.read_text())


def pane(tab):
    return dict(workspace_id="ws-A", tab_id=tab, pane_id="pane-" + tab)


if (group, op) == ("workspace", "list"):
    result = dict(type="workspace_list", workspaces=[workspace] if tabs else [])
elif (group, op) in (("workspace", "create"), ("tab", "create")):
    tab = f"T{len(tabs) + 1}"
    tabs.append(tab)
    state.write_text(json.dumps(tabs))
    result = dict(type=group + "_created", workspace=workspace,
                  tab=dict(workspace_id="ws-A", tab_id=tab, pane_count=1), root_pane=pane(tab))
    if os.environ.get("JEEVES_TEST_MOVED_PANE"):
        result["root_pane"]["tab_id"] = "another-tab"
elif (group, op) == ("tab", "rename"):
    result = dict(type="tab_info")
elif (group, op) == ("pane", "get"):
    result = dict(type="pane_info", pane=pane(args[0].removeprefix("pane-")))
elif (group, op) == ("pane", "process-info"):
    pid = int(os.environ["JEEVES_TEST_SHELL_PID"])
    result = dict(type="pane_process_info", process_info=dict(pane_id=args[-1], shell_pid=pid,
                  foreground_process_group_id=pid, foreground_processes=[dict(pid=pid)]))
elif (group, op) == ("pane", "run"):
    launcher, = shlex.split(args[1])
    subprocess.run([launcher], check=True)
    result = dict(type="ok")
else:
    raise ValueError((group, op, args))
print(json.dumps(dict(id=f"cli:{group}:{op.replace('-', '_')}", result=result)))
