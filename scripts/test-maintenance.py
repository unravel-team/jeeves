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

from plugin_consent_fixture import link

binary = str(Path(sys.argv[1]).resolve())
packages = Path(sys.argv[2]).resolve()


def local_changes_jj(root):
    home = root / "home"
    tree = root / "repositories"
    (home / "config").mkdir(parents=True)
    (home / ".beads").mkdir()
    env = {k: v for k, v in os.environ.items() if not k.startswith(("JEEVES_", "JJ_", "GIT_"))}
    env.update(JEEVES_NO_UPDATE_CHECK="1", HOME=str(root), JJ_CONFIG=os.devnull, JJ_USER="Fixture", JJ_EMAIL="fixture@example.invalid",
               GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_SYSTEM=os.devnull, GIT_ALLOW_PROTOCOL="file")
    jj = shutil.which("jj", path=env["PATH"])
    assert jj, "jj is required for the local-changes fixtures"

    def run(cwd, *args):
        result = subprocess.run(args, cwd=cwd, env=env, capture_output=True, text=True, timeout=10)
        assert result.returncode == 0, result
        return result.stdout

    def read(repo, *args):
        return run(repo, jj, "--at-op=@", *args)

    def init(relative):
        repo = tree / relative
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

    abandoned = init("synthetic/abandoned")
    change(abandoned, "orphaned-draft")
    draft = read(abandoned, "log", "--no-graph", "-r", "@", "-T", "commit_id")
    run(abandoned, jj, "new", "root()")
    refs = run(abandoned, "git", "for-each-ref", "--points-at", draft, "--format=%(refname)").splitlines()
    assert refs and all(ref.startswith("refs/jj/keep/") for ref in refs), refs

    active = init("synthetic/active/active.root")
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
        return {row["repo"]: row for row in json.loads(run(home, binary, "--home", str(home), "local-changes", "--json"))["repositories"]}

    rows = report()
    observed = {}
    for repo in (tagged, abandoned, active):
        row = rows[str(repo)]
        assert row["remote"] and not row["error"], row
        observed[repo.name] = sorted(c["subject"] for c in row["commits"])
    assert observed == {"tagged": [], "abandoned": [],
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


def local_changes_push(root):
    """Plan pushes on real repositories, then run the push split's script on local bare remotes."""
    home = root / "home"
    tree = root / "repositories"
    tools = root / "tools"
    (home / "config").mkdir(parents=True)
    (home / ".beads").mkdir()
    tools.mkdir()
    env = {k: v for k, v in os.environ.items() if not k.startswith(("JEEVES_", "JJ_", "GIT_", "REX_"))}
    env.update(JEEVES_NO_UPDATE_CHECK="1", HOME=str(root), JJ_CONFIG=os.devnull, JJ_USER="Fixture", JJ_EMAIL="fixture@example.invalid",
               GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_SYSTEM=os.devnull, GIT_ALLOW_PROTOCOL="file",
               GIT_AUTHOR_NAME="Fixture", GIT_AUTHOR_EMAIL="fixture@example.invalid",
               GIT_COMMITTER_NAME="Fixture", GIT_COMMITTER_EMAIL="fixture@example.invalid",
               SHELL="/bin/echo", PATH=f"{tools}:{env['PATH']}")
    jj = shutil.which("jj", path=env["PATH"])
    assert jj, "jj is required for the local-changes fixtures"
    # The split reports to the board with rex. Record the report. Never reach a Rex server.
    rex = tools / "rex"
    rex.write_text(f"#!/bin/sh\nprintf '%s\\n' \"$5\" >>'{root}/reports'\n")
    rex.chmod(0o700)

    def run(cwd, *args, code=0):
        result = subprocess.run(args, cwd=cwd, env=env, capture_output=True, text=True, timeout=20)
        assert result.returncode == code, result
        return result.stdout + result.stderr

    def commit_id(repo, rev):
        return run(repo, jj, "--ignore-working-copy", "log", "--no-graph", "-r", rev, "-T", "commit_id")

    def change(repo, name):
        (repo / name).write_text(name + "\n")
        run(repo, jj, "commit", "-m", name)

    def remote(name):
        path = root / "remotes" / (name + ".git")
        path.mkdir(parents=True)
        run(path, "git", "init", "--bare", "--initial-branch=main")
        return path

    def pushed(name, bookmark="main", origin="origin"):
        """A jj repository with one commit on a remote bookmark and a fresh empty change."""
        repo = tree / name
        repo.mkdir(parents=True)
        run(repo, jj, "git", "init")
        run(repo, jj, "git", "remote", "add", origin, str(remote(name)))
        change(repo, "base")
        run(repo, jj, "bookmark", "create", bookmark, "-r", "@-")
        run(repo, jj, "git", "push", "--remote", origin, "--bookmark", bookmark)
        return repo

    # The reported topology: the bookmark is one commit behind @-, @ is empty,
    # and a second workspace holds three more commits with no bookmark.
    behind = pushed("behind.root", "osx")
    change(behind, "next")
    run(behind, jj, "workspace", "add", "--name", "side", "-r", "osx", str(tree / "behind.side"))
    for name in ("side-1", "side-2", "side-3"):
        change(tree / "behind.side", name)
    moved = pushed("moved")
    change(moved, "next")
    run(moved, jj, "bookmark", "set", "main", "-r", "@-")
    unfinished = pushed("unfinished")
    change(unfinished, "next")
    (unfinished / "draft").write_text("draft\n")
    run(unfinished, jj, "status")
    shared = pushed("shared")
    run(shared, jj, "bookmark", "create", "other", "-r", "main")
    change(shared, "next")
    untracked = pushed("untracked")
    change(untracked, "next")
    run(untracked, jj, "bookmark", "create", "topic", "-r", "@-")
    change(untracked, "after")
    bare = tree / "bare"
    bare.mkdir()
    run(bare, jj, "git", "init")
    run(bare, jj, "git", "remote", "add", "origin", str(remote("bare")))
    change(bare, "base")
    diverged = pushed("diverged")
    run(diverged, jj, "describe", "--ignore-immutable", "-r", "main", "-m", "rewritten")
    change(diverged, "next")
    mirrors = pushed("mirrors", origin="first")
    run(mirrors, jj, "git", "remote", "add", "second", str(remote("mirrors-second")))
    change(mirrors, "next")
    rejected = pushed("rejected")
    change(rejected, "next")
    hook = root / "remotes/rejected.git/hooks/pre-receive"
    hook.write_text("#!/bin/sh\necho 'fixture remote refuses this push' >&2\nexit 1\n")
    hook.chmod(0o700)
    lonely = tree / "lonely"
    lonely.mkdir()
    run(lonely, jj, "git", "init")
    change(lonely, "base")
    branch = tree / "branch"
    run(tree, "git", "clone", str(remote("branch")), str(branch))
    for name, args in (("base", ("push", "-u", "origin", "main")), ("next", None)):
        (branch / name).write_text(name + "\n")
        run(branch, "git", "add", name)
        run(branch, "git", "commit", "-m", name)
        if args:
            run(branch, "git", *args)
    detached = tree / "detached"
    run(tree, "git", "clone", str(branch), str(detached))
    run(detached, "git", "checkout", "--detach")
    (detached / "more").write_text("more\n")
    run(detached, "git", "add", "more")
    run(detached, "git", "commit", "-m", "more")
    repos = (behind, moved, unfinished, shared, untracked, bare, diverged, mirrors, rejected, lonely, branch, detached)
    (home / "config/jeeves.json").write_text(json.dumps(dict(
        state_dir=str(root / "state"), repositories=dict(root=str(tree)), tools=dict(jj=jj))))
    (home / ".beads/issues.jsonl").write_text("".join(
        json.dumps(dict(id=repo.name, status="open", description=f"Project: {repo}")) + "\n" for repo in repos))

    def report():
        rows = json.loads(run(home, binary, "--home", str(home), "local-changes", "--json"))["repositories"]
        return {Path(row["repo"]).name: row for row in rows}

    rows = report()
    for repo in repos:
        assert not rows[repo.name]["error"], rows[repo.name]
    tip = commit_id(behind, "@-")
    assert rows["behind.root"]["ahead_count"] == 4 and rows["behind.root"]["push"] == dict(
        remote="origin", bookmark="osx", commit=tip, move=True, count=1, reason=""), rows["behind.root"]
    assert rows["moved"]["push"] == dict(remote="origin", bookmark="main", commit=commit_id(moved, "@-"),
                                         move=False, count=1, reason=""), rows["moved"]
    assert rows["rejected"]["push"]["reason"] == "" and rows["rejected"]["push"]["move"], rows["rejected"]
    assert rows["branch"]["push"] == dict(remote="origin/main", bookmark="main", commit=run(branch, "git", "rev-parse", "HEAD").strip(),
                                          move=False, count=1, reason=""), rows["branch"]
    for name, reason in (("unfinished", "The working copy change is not finished."),
                         ("shared", "Several bookmarks are nearest to @-: main, other."),
                         ("untracked", "Bookmark topic is not tracked on origin."),
                         ("bare", "No bookmark is on or behind @-."),
                         ("diverged", "Bookmark main and main@origin diverged."),
                         ("mirrors", "Several remotes and none is named origin."),
                         ("lonely", "No remote."),
                         ("detached", "HEAD is not on a branch.")):
        plan = rows[name]["push"]
        assert plan["reason"].startswith(reason) and plan["count"] == 0 and plan["bookmark"] == "", (name, plan)

    # Run the script of the push split, exactly as the bridge passes it to /bin/sh.
    bridge = (Path(__file__).resolve().parent.parent / "src/assets/rex/bridge.lua").read_text()
    script = bridge.split("options.command={'/bin/sh','-c',[[\n", 1)[1].split("]],'jeeves-push'", 1)[0]

    def split(*names, code=0):
        argv = ["/bin/sh", "-c", script, "jeeves-push", "session", "board"]
        for name in names:
            row = rows[name]
            plan = row["push"]
            argv += [row["path"], row["vcs"], plan["remote"], plan["bookmark"], plan["commit"] if plan["move"] else ""]
        (root / "reports").unlink(missing_ok=True)
        return run(root, *argv, code=code), json.loads((root / "reports").read_text())["args"]

    before = sorted((root / "remotes/behind.root.git").rglob("*"))
    refused, result = split("rejected", "behind.root")
    assert "fixture remote refuses this push" in refused and "Push failed (exit 1). Stopping here." in refused, refused
    assert result == dict(done=0, code=1) and sorted((root / "remotes/behind.root.git").rglob("*")) == before, result
    output, result = split("behind.root", "moved", "branch")
    assert result == dict(done=3, code=0), (output, result)
    assert f"$ jj bookmark set osx -r {tip}" in output and "$ jj git push --remote origin --bookmark osx" in output, output
    assert "$ jj bookmark set main" not in output and "$ git push" in output, output
    for name, ref, commit in (("behind.root", "osx", tip), ("moved", "main", rows["moved"]["push"]["commit"]),
                              ("branch", "main", rows["branch"]["push"]["commit"])):
        assert run(root / "remotes" / (name + ".git"), "git", "rev-parse", "refs/heads/" + ref).strip() == commit, name
    assert commit_id(behind, "osx") == tip and commit_id(behind, "@-") == tip
    rows = report()
    assert rows["moved"]["ahead_count"] == 0 and rows["branch"]["ahead_count"] == 0, rows
    # The three commits of the other workspace remain, and the board says where they are.
    left = rows["behind.root"]
    assert left["ahead_count"] == 3 and left["push"]["reason"].startswith(
        "Bookmark osx at @- is already on origin. The local commits are on other heads."), left


with tempfile.TemporaryDirectory(prefix="local-changes-push-") as temp:
    local_changes_push(Path(temp).resolve())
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
    env.update(JEEVES_NO_UPDATE_CHECK="1", HOME=str(root), JEEVES_HOME=str(home), PATH="/nonexistent")

    def run(*args, error=None):
        p = subprocess.run([binary, *args], env=env, capture_output=True, text=True, timeout=10)
        assert p.returncode == (1 if error else 0), p
        if error:
            if "--json" in args:
                assert error in json.loads(p.stdout)["message"] and p.stderr == "", p
            else:
                assert error in p.stderr and p.stdout == "", p
        return p.stdout

    def save(path):
        config.write_text(json.dumps(dict(state_dir=str(root / "state"), repositories=dict(root=str(path)))))

    save(root)
    run("housekeeping", error="dedicated repository tree")
    run("local-changes", "--json", error="dedicated repository tree")
    save(tree)
    for package in ("session_learning", "spring_cleaning"):
        link(binary, root, packages/package)
    rows = json.loads(run("local-changes", "--json"))["repositories"]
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
        run("plugin", "run", "session_learning", "extract", "--since", "2026-01-01T00:00:00Z",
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
    data = json.loads(run("plugin", "run", "spring_cleaning", "inventory", "--section", "credentials"))
    findings = data["sections"]["credentials"]
    assert len(findings) == 1 and findings[0]["fingerprint"] == hashlib.sha256(token.encode()).hexdigest()[:16] and findings[0]["count"] == 2, "token boundary or fingerprint regression"
    assert token not in json.dumps(data) and slack not in json.dumps(data), "synthetic token disclosed"
    service = root / "Library/LaunchAgents/nested.plist"
    service.parent.mkdir(parents=True)
    service.write_text(f"<plist><dict><key>Label</key><string>test&amp;lt;entity&#x21;</string><key>Program</key><string>{root}/program</string><key>EnvironmentVariables</key><dict><key>Program</key><string>/nonexistent/nested</string></dict></dict></plist>")
    processes = json.loads(run("plugin", "run", "spring_cleaning", "inventory", "--section", "processes"))["sections"]["processes"]
    service_row = next(row for row in processes if row.get("source") == str(service))
    assert service_row["program"] == str(root / "program") and service_row["label"] == "test&lt;entity!", "nested plist dictionary or XML entity decoded incorrectly"
    assert sorted(p.relative_to(root/"state").as_posix() for p in (root/"state").rglob("*") if p.is_file()) == [], "inventory wrote state files"
    assert ledger.read_text().startswith("not-json\n"), "inventory changed the ledger"
with tempfile.TemporaryDirectory(prefix="local-changes-jj-") as temp:
    local_changes_jj(Path(temp).resolve())
print("maintenance safety contracts passed")
