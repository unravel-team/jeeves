#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
"""Release versions use the committed parent of a jj sibling workspace."""
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def run(cwd, *args, ok=True):
    p = subprocess.run(args, cwd=cwd, text=True, capture_output=True)
    if ok and p.returncode:
        raise AssertionError((args, p.stderr))
    return p


with tempfile.TemporaryDirectory(prefix="version-") as tmp:
    base = Path(tmp)
    repo = base / "repo"
    repo.mkdir()
    run(repo, "jj", "git", "init")
    run(repo, "jj", "describe", "-m", "initial", "--config", "user.name=Test", "--config", "user.email=test@example.invalid")
    run(repo, "jj", "new")
    workspace = base / "sibling"
    run(repo, "jj", "workspace", "add", str(workspace))
    (workspace / "scripts").mkdir()
    shutil.copy2(ROOT / "scripts/release.sh", workspace / "scripts/release.sh")
    (workspace / "VERSION").write_text("2.3\n")
    script = str(workspace / "scripts/release.sh")
    # The empty working change and unsnapshotted files must not affect the patch.
    assert run(workspace, script, "build-version").stdout == "2.3.1\n"
    # Move only the default workspace's parent. Sibling version remains pinned.
    (repo / "new-file").write_text("new default parent\n")
    run(repo, "jj", "commit", "-m", "second", "--config", "user.name=Test", "--config", "user.email=test@example.invalid")
    assert run(workspace, script, "build-version").stdout == "2.3.1\n"
    git_dir = Path(run(workspace, "jj", "--ignore-working-copy", "git", "root").stdout.strip())
    parent = run(workspace, "jj", "--ignore-working-copy", "log", "-r", "@-", "--no-graph", "-T", "commit_id").stdout.strip()
    (git_dir / "shallow").write_text(parent + "\n")
    failed = run(workspace, script, "build-version", ok=False)
    assert failed.returncode == 2 and "full Git history" in failed.stderr, failed
    assert run(workspace, script, "version").stdout == "2.3.0-unknown\n"
print("jj workspace version contracts passed")
