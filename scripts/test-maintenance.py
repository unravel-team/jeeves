#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
"""Maintenance refusal and read-only boundaries, without live tools or data."""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

binary = str(Path(sys.argv[1]).resolve())
go = str(Path(sys.argv[2]).resolve()) if len(sys.argv) > 2 else None


def local_changes_jj(root):
    home = root / "home"
    tree = root / "repositories"
    (home / "config").mkdir(parents=True)
    (home / ".beads").mkdir()
    env = {k: v for k, v in os.environ.items() if not k.startswith(("JEEVES_", "JJ_", "GIT_"))}
    env.update(HOME=str(root), JJ_CONFIG=os.devnull, JJ_USER="Fixture", JJ_EMAIL="fixture@example.invalid",
               GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_SYSTEM=os.devnull, GIT_ALLOW_PROTOCOL="file")
    jj = shutil.which("jj", path=env["PATH"])
    assert jj, "jj is required for the local-changes fixtures"

    def run(cwd, *args):
        result = subprocess.run(args, cwd=cwd, env=env, capture_output=True, text=True, timeout=10)
        assert result.returncode == 0, result
        return result.stdout

    def read(repo, *args):
        return run(repo, jj, "--at-op=@", *args)

    def init(name):
        repo = tree / "synthetic" / name / f"{name}.root"
        repo.mkdir(parents=True)
        run(repo, jj, "git", "init", "--colocate")
        # An inert remote URL is enough for cases that do not fetch.
        run(repo, "git", "config", "remote.origin.url", str(root / "absent"))
        return repo

    def change(repo, name):
        (repo / name).write_text(name + "\n")
        run(repo, jj, "describe", "-m", name)

    tagged = init("tagged")
    change(tagged, "tag-ancestor")
    run(tagged, jj, "new")
    change(tagged, "tag-target")
    tip = read(tagged, "log", "--no-graph", "-r", "@", "-T", "commit_id")
    source = root / "tag-source.git"
    run(root, "git", "clone", "--bare", "--local", str(tagged), str(source))
    run(source, "git", "update-ref", "refs/tags/v1", tip)
    run(tagged, "git", "config", "remote.origin.url", str(source))
    run(tagged, jj, "git", "fetch", "--remote", "origin", "--tag", "v1")
    assert read(tagged, "log", "--no-graph", "-r", "remote_tags(remote=origin)", "-T", "commit_id") == tip

    abandoned = init("abandoned")
    change(abandoned, "orphaned-draft")
    draft = read(abandoned, "log", "--no-graph", "-r", "@", "-T", "commit_id")
    run(abandoned, jj, "new", "root()")
    refs = run(abandoned, "git", "for-each-ref", "--points-at", draft, "--format=%(refname)").splitlines()
    assert refs and all(ref.startswith("refs/jj/keep/") for ref in refs), refs

    active = init("active")
    change(active, "bookmarked-draft")
    run(active, jj, "bookmark", "set", "draft")
    run(active, jj, "new", "root()")
    sibling = active.with_name("active.sibling")
    run(active, jj, "workspace", "add", "-r", "root()", str(sibling))
    change(sibling, "workspace-draft")
    (active / "unsnapshotted").write_text("Unrecorded local edit\n")

    (home / "config/jeeves.json").write_text(json.dumps(dict(
        state_dir=str(root / "state"), repositories=dict(root=str(tree)), tools=dict(jj=jj))))
    (home / ".beads/issues.jsonl").write_text("".join(
        json.dumps(dict(id=repo.name, status="open", description=f"Project: {repo}")) + "\n"
        for repo in (tagged, abandoned, active)))

    def report():
        return {row["repo"]: row for row in json.loads(run(home, binary, "--home", str(home), "local-changes", "--json"))}

    rows = report()
    observed = {}
    for repo in (tagged, abandoned, active):
        row = rows[str(repo)]
        assert row["remote"] and not row["error"], row
        observed[repo.name] = sorted(c["subject"] for c in row["commits"])
    assert observed == {"tagged.root": [], "abandoned.root": [],
                        "active.root": ["bookmarked-draft", "workspace-draft"]}, observed

    # Create two operation heads without a race. No subsequent fixture command integrates them.
    base = read(abandoned, "op", "log", "--no-graph", "--limit", "1", "-T", "id")
    run(abandoned, jj, "bookmark", "set", "first")
    run(abandoned, jj, f"--at-op={base}", "bookmark", "set", "second")
    heads = abandoned / ".jj/repo/op_heads/heads"
    before = sorted(p.name for p in heads.iterdir())
    assert len(before) == 2, before
    row = report()[str(abandoned)]
    assert "multiple jj operations" in row["error"] and "jj --ignore-working-copy log" in row["error"], row
    assert sorted(p.name for p in heads.iterdir()) == before, "local-changes merged operation heads"


with tempfile.TemporaryDirectory(prefix="maintenance-") as temp:
    root = Path(temp).resolve()
    home = root / "home"
    (home / "config").mkdir(parents=True)
    (home / ".beads").mkdir()
    ledger = home / ".beads/issues.jsonl"
    ledger.write_text('not-json\n{"id":"closed","status":"closed","description":"Project: /not/read"}\n')
    config = home / "config/jeeves.json"
    tree = root / "repositories"
    tree.mkdir()
    env = {k: v for k, v in os.environ.items() if not k.startswith(("JEEVES_", "REX_"))}
    env.update(HOME=str(root), JEEVES_HOME=str(home), PATH="/nonexistent")

    def run(*args, error=None):
        p = subprocess.run([binary, *args], env=env, capture_output=True, text=True, timeout=10)
        assert p.returncode == (2 if error else 0), p
        if error:
            assert error in p.stderr and p.stdout == "", p
        return p.stdout

    def save(path):
        config.write_text(json.dumps(dict(state_dir=str(root / "state"), repositories=dict(root=str(path)))))

    save(root)
    run("housekeeping", error="dedicated repository tree")
    run("local-changes", "--json", error="dedicated repository tree")
    save(tree)
    rows = json.loads(run("local-changes", "--json"))
    assert len(rows) == 1 and rows[0]["repo"] == str(home) and rows[0]["commits"] == [] and "not a jj or Git repository" in rows[0]["error"], rows
    # Reports may be references, but an escaped report is not authority to read.
    outside = root / "outside-report"
    outside.write_text("not a report from the instance")
    report = home / "projects/project/progress.md"
    report.parent.mkdir(parents=True)
    report.symlink_to(outside)
    run("local-changes", "--json", error="report outside instance")
    # An extraction lock prevents concurrent writers before any source is read.
    out = root / "private-extract"
    out.mkdir(mode=0o700)
    lock = out / "extract.lock"
    lock.touch(mode=0o600)
    with lock.open("r+") as held:
        fcntl.flock(held, fcntl.LOCK_EX | fcntl.LOCK_NB)
        run("session-learning", "extract", "--since", "2026-01-01T00:00:00Z",
            "--until", "2026-01-02T00:00:00Z", "--out", str(out),
            "--pi-root", str(root / "absent-source"), error="another process holds")
    assert not (out / "inventory.json").exists(), "contending extraction wrote output"
    # Token boundary behavior differs from simple prefix searching. A word suffix
    # invalidates the token; trailing punctuation is not part of its fingerprint.
    token = "ghp_" + "Ab7Q" * 6
    slack = "xoxb-" + "Cd8R" * 5
    source = root / ".pi/agent/sessions/boundaries.jsonl"
    source.parent.mkdir(parents=True)
    source.write_text(token + "_suffix\n" + token + "-\n" + token + "\n" + slack + "_suffix\n")
    data = json.loads(run("spring-clean", "--section", "credentials"))
    findings = data["sections"]["credentials"]
    assert len(findings) == 1 and findings[0]["fingerprint"] == hashlib.sha256(token.encode()).hexdigest()[:16] and findings[0]["count"] == 2, "token boundary or fingerprint regression"
    assert token not in json.dumps(data) and slack not in json.dumps(data), "synthetic token disclosed"
    service = root / "Library/LaunchAgents/nested.plist"
    service.parent.mkdir(parents=True)
    service.write_text(f"<plist><dict><key>Label</key><string>test&amp;lt;entity&#x21;</string><key>Program</key><string>{root}/program</string><key>EnvironmentVariables</key><dict><key>Program</key><string>/nonexistent/nested</string></dict></dict></plist>")
    processes = json.loads(run("spring-clean", "--section", "processes"))["sections"]["processes"]
    service_row = next(row for row in processes if row.get("source") == str(service))
    assert service_row["program"] == str(root / "program") and service_row["label"] == "test&lt;entity!", "nested plist dictionary or XML entity decoded incorrectly"
    if go:
        expected = subprocess.run([go, "spring-clean", "--section", "processes"], env=env, capture_output=True, text=True, timeout=10)
        reference_service = next(row for row in json.loads(expected.stdout)["sections"]["processes"] if row.get("source") == str(service))
        assert reference_service == service_row, "Go plist metadata mismatch"
        for args in (("spring-clean", "--help"), ("session-learning", "extract", "--help"), ("session-learning", "extract", "--unknown"), ("session-learning", "extract", "--max-message-chars=invalid"), ("session-learning", "extract", "--max-message-chars=-2")):
            actual = subprocess.run([binary, *args], env=env, capture_output=True, text=True, timeout=10)
            expected = subprocess.run([go, *args], env=env, capture_output=True, text=True, timeout=10)
            assert (actual.returncode, actual.stdout, actual.stderr) == (expected.returncode, expected.stdout, expected.stderr), f"usage mismatch for {args}"
        p = subprocess.run([go, "spring-clean", "--section", "credentials"], env=env, capture_output=True, text=True, timeout=10)
        assert p.returncode == 0, p.stderr
        assert json.loads(p.stdout)["sections"]["credentials"] == findings, "Go token boundary mismatch"
    assert not (root / "state").exists(), "read-only inventory created runtime state"
    assert ledger.read_text().startswith("not-json\n"), "inventory changed the ledger"
with tempfile.TemporaryDirectory(prefix="local-changes-jj-") as temp:
    local_changes_jj(Path(temp).resolve())
print("maintenance safety contracts passed")
