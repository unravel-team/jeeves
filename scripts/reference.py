#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
"""Export a pinned read-only jj reference for repeatable offline comparison."""
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT.parent.parent / "jeeves/jeeves.root"
REVISION = "23132157dcefcfeee8c2ac4f503b9ef83657dffc"
DEST = ROOT / ".agents/plans/go-source"


def jj(*args):
    return subprocess.check_output(["jj", "--ignore-working-copy", "--no-pager", *args], cwd=SOURCE)


if __name__ == "__main__":
    revision = jj("log", "-r", REVISION, "--no-graph", "-T", "commit_id").decode().strip()
    marker = DEST / ".reference"
    if not (marker.exists() and marker.read_text().strip() == revision):
        # Refuse stale mixed snapshots. Never remove another checkout or overwrite it.
        if DEST.exists():
            raise SystemExit("Reference snapshot exists with another revision; inspect it before replacing")
        DEST.mkdir(parents=True)
        for name in jj("file", "list", "-r", revision).decode().splitlines():
            if Path(name).is_absolute() or ".." in Path(name).parts:
                raise SystemExit("Unsafe reference path: " + name)
            path = DEST / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(jj("file", "show", "-r", revision, name))
    for name in jj("file", "list", "-r", revision, "-T", 'if(executable, path ++ "\\n")').decode().splitlines():
        (DEST / name).chmod(0o755)
    marker.write_text(revision + "\n")
    print("Go reference:", revision)
