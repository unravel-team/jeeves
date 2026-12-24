#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
"""Maintenance refusal and read-only boundaries, without live tools or data."""
import fcntl
import hashlib
import json
import os
import re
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

    def run(cwd, *args, code=0, env=env):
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
    lonely = tree / "lonely"
    lonely.mkdir()
    run(lonely, jj, "git", "init")
    change(lonely, "base")

    def git_commit(repo, name):
        (repo / name).write_text(name + "\n")
        run(repo, "git", "add", name)
        run(repo, "git", "commit", "-m", name)
        return run(repo, "git", "rev-parse", "HEAD").strip()

    def cloned(name):
        """A Git clone with one pushed commit on main and one local commit."""
        repo = tree / name
        run(tree, "git", "clone", str(remote(name)), str(repo))
        git_commit(repo, "base")
        run(repo, "git", "push", "-u", "origin", "main")
        git_commit(repo, "next")
        return repo

    def ahead(name, bookmark="main"):
        """A jj repository whose bookmark is one commit behind @-."""
        repo = pushed(name, bookmark)
        change(repo, "next")
        return repo

    def ref(name, branch="main"):
        """The commit of a branch on a bare remote, or nothing."""
        return run(root / "remotes" / (name + ".git"), "git", "for-each-ref", "--format=%(objectname)", "refs/heads/" + branch).strip()

    def advance(name):
        """Another clone pushes one more commit to main on the remote."""
        other = root / "others" / name
        run(root, "git", "clone", str(root / "remotes" / (name + ".git")), str(other))
        git_commit(other, "elsewhere")
        run(other, "git", "push", "origin", "HEAD:refs/heads/main")

    branch = cloned("branch")
    detached = tree / "detached"
    run(tree, "git", "clone", str(branch), str(detached))
    run(detached, "git", "checkout", "--detach")
    git_commit(detached, "more")
    # Push configuration that sends a plain `git push` elsewhere: every matching branch, a tag, another remote.
    matching = cloned("matching")
    run(matching, "git", "remote", "add", "mirror", str(remote("matching-mirror")))
    run(matching, "git", "checkout", "-b", "side", "origin/main")
    run(matching, "git", "push", "-u", "origin", "side")
    git_commit(matching, "side-next")
    run(matching, "git", "tag", "v1")
    run(matching, "git", "checkout", "main")
    for key, value in (("push.default", "matching"), ("push.followTags", "true"), ("remote.pushDefault", "mirror"),
                       ("branch.main.pushRemote", "mirror"), ("branch.side.pushRemote", "mirror")):
        run(matching, "git", "config", key, value)
    git_stale = cloned("git-stale")
    git_url = cloned("git-url")
    git_ref = cloned("git-ref")
    git_behind = cloned("git-behind")
    advance("git-behind")
    run(git_behind, "git", "fetch", "origin")
    # One finished commit under a fresh empty change, like a dotfiles checkout on bookmark osx.
    dotfiles = ahead("dotfiles", "osx")
    stale_rewrite = ahead("stale-rewrite")
    stale_ahead = ahead("stale-ahead")
    keep_ahead = ahead("keep-ahead")
    run(keep_ahead, jj, "bookmark", "set", "main", "-r", "@-")
    keep_rewrite = ahead("keep-rewrite")
    run(keep_rewrite, jj, "bookmark", "set", "main", "-r", "@-")
    (keep_rewrite / "draft").write_text("draft\n")
    run(keep_rewrite, jj, "status")
    # Fixtures for a push whose exit status and outcome differ, and for a change during the push.
    git_lost = cloned("git-lost")
    git_blind = cloned("git-blind")
    git_race = cloned("git-race")
    git_reject = cloned("git-reject")
    for name in ("rejected", "git-reject"):
        hook = root / "remotes" / (name + ".git") / "hooks/pre-receive"
        hook.write_text("#!/bin/sh\necho 'fixture remote refuses this push' >&2\nexit 1\n")
        hook.chmod(0o700)
    # The remote URL is an alias that one insteadOf rule resolves.
    git_rewrite = cloned("git-rewrite")
    run(git_rewrite, "git", "config", f"url.{root}/remotes/.insteadOf", "alias:")
    run(git_rewrite, "git", "remote", "set-url", "origin", "alias:git-rewrite.git")
    jj_lost = ahead("jj-lost")
    jj_blind = ahead("jj-blind")
    jj_race = ahead("jj-race")
    jj_url_race = ahead("jj-url-race")
    jj_url = ahead("jj-url")
    jj_ref = ahead("jj-ref")
    current = ahead("current")
    repos = (behind, moved, unfinished, shared, untracked, bare, diverged, mirrors, rejected, lonely, branch, detached,
             matching, git_stale, git_url, git_ref, git_behind, dotfiles, stale_rewrite, stale_ahead, keep_ahead,
             keep_rewrite, jj_url, jj_ref, current, git_lost, git_blind, git_race, git_reject, git_rewrite, jj_lost,
             jj_blind, jj_race, jj_url_race)
    (home / "config/jeeves.json").write_text(json.dumps(dict(
        state_dir=str(root / "state"), repositories=dict(root=str(tree)), tools=dict(jj=jj))))
    (home / ".beads/issues.jsonl").write_text("".join(
        json.dumps(dict(id=repo.name, status="open", description=f"Project: {repo}")) + "\n" for repo in repos))

    def report():
        rows = json.loads(run(home, binary, "--home", str(home), "local-changes", "--json"))["repositories"]
        return {Path(row["repo"]).name: row for row in rows}

    def url(name):
        return str(root / "remotes" / (name + ".git"))

    rows = report()
    for repo in repos:
        assert not rows[repo.name]["error"], rows[repo.name]
    tip = commit_id(behind, "@-")
    base = commit_id(behind, "osx")
    # The plan names the whole approved scope: remote and URL, both refs and all three commits.
    assert rows["behind.root"]["ahead_count"] == 4 and rows["behind.root"]["push"] == dict(
        remote="origin", url=url("behind.root"), bookmark="osx", ref="refs/heads/osx", commit=tip, local_commit=base,
        remote_commit=base, head="@-", move=True, count=1, reason=""), rows["behind.root"]
    assert ref("behind.root", "osx") == base
    assert rows["moved"]["push"] == dict(
        remote="origin", url=url("moved"), bookmark="main", ref="refs/heads/main", commit=commit_id(moved, "@-"),
        local_commit=commit_id(moved, "@-"), remote_commit=ref("moved"), head="@-", move=False, count=1, reason=""), rows["moved"]
    assert rows["keep-rewrite"]["push"]["head"] == "" and not rows["keep-rewrite"]["push"]["move"], rows["keep-rewrite"]
    assert rows["rejected"]["push"]["reason"] == "" and rows["rejected"]["push"]["move"], rows["rejected"]
    head = run(branch, "git", "rev-parse", "HEAD").strip()
    assert rows["branch"]["push"] == dict(
        remote="origin", url=url("branch"), bookmark="main", ref="refs/heads/main", commit=head, local_commit=head,
        remote_commit=ref("branch"), head="HEAD", move=False, count=1, reason=""), rows["branch"]
    # Only the checked-out branch is in the plan, to its upstream and not to the push remote.
    assert rows["matching"]["ahead_count"] == 2 and rows["matching"]["push"]["remote"] == "origin", rows["matching"]
    assert rows["matching"]["push"]["url"] == url("matching") and rows["matching"]["push"]["count"] == 1, rows["matching"]
    for name, reason in (("unfinished", "The working copy change is not finished."),
                         ("shared", "Several bookmarks are nearest to @-: main, other."),
                         ("untracked", "Bookmark topic is not tracked on origin."),
                         ("bare", "No bookmark is on or behind @-."),
                         ("diverged", "Bookmark main and main@origin diverged."),
                         ("mirrors", "Several remotes and none is named origin."),
                         ("lonely", "No remote."),
                         ("git-behind", "Branch main and origin/main diverged."),
                         ("detached", "HEAD is not on a branch.")):
        plan = rows[name]["push"]
        assert plan["reason"].startswith(reason) and plan["count"] == 0 and plan["bookmark"] == "", (name, plan)
        assert plan["url"] == plan["commit"] == plan["local_commit"] == plan["remote_commit"] == "", (name, plan)

    # Run the script of the push split, exactly as the bridge passes it to /bin/sh.
    bridge = (Path(__file__).resolve().parent.parent / "src/assets/rex/bridge.lua").read_text()
    script = bridge.split("options.command={'/bin/sh','-c',[[\n", 1)[1].split("]],'jeeves-push'", 1)[0]
    operations = iter(range(4100, 4200))
    # A jj repository runs jj commands only. Git commands are for repositories with no .jj directory.
    for part in (script.split('if [ "$vcs" = jj ]; then', 1)[1].split("\n  else\n", 1)[0],
                 *(line for line in script.splitlines() if line.startswith(("jjid()", "jjurl()", "jjfetch()", "  run jj", "  jj ")))):
        code = "\n".join(line.split("#")[0] for line in part.splitlines())
        assert "git" not in re.sub(r'\bjj( --[a-z-]+(="\$\w+")?)* git ', "", code), part

    # Stand-ins for jj and git that run the real tool and then change what the caller sees:
    # a push that ends with exit 75, a remote that cannot be read after the push, and a
    # change by another actor immediately before the push. Only a split with faults uses them.
    faulty = root / "faulty"
    faulty.mkdir()
    for tool in ("jj", "git"):
        stand_in = faulty / tool
        stand_in.write_text(f"""#!/bin/sh
fault='{root}/fault' real='{shutil.which(tool, path=env["PATH"])}'
case " $* " in *" push "*)
  [ ! -e "$fault/{tool}-before-push" ] || . "$fault/{tool}-before-push"
  "$real" "$@"; code=$?
  : >"$fault/pushed"
  [ ! -e "$fault/{tool}-push-exit" ] || exit 75
  exit "$code" ;;
esac
case " $* " in *" fetch "*|*" ls-remote "*) [ ! -e "$fault/pushed" ] || [ ! -e "$fault/{tool}-blind" ] || exit 69 ;; esac
exec "$real" "$@"
""")
        stand_in.chmod(0o700)

    def split(*names, faults=None, code=0):
        """Run one batch on the reviewed plans. Return the output and the one report to the board."""
        op = next(operations)
        shutil.rmtree(root / "fault", ignore_errors=True)
        (root / "fault").mkdir()
        for name, text in (faults or {}).items():
            (root / "fault" / name).write_text(text)
        used = dict(env, PATH=f"{faulty}:{env['PATH']}") if faults else env
        argv = ["/bin/sh", "-c", script, "jeeves-push", "session", "board", str(op)]
        for name in names:
            row = rows[name]
            plan = row["push"]
            assert plan["reason"] == "", (name, plan)
            argv += [row["path"], row["vcs"], plan["remote"], plan["url"], plan["bookmark"], plan["ref"], plan["commit"],
                     plan["local_commit"], plan["remote_commit"], plan["head"], "1" if plan["move"] else ""]
        (root / "reports").unlink(missing_ok=True)
        output = run(root, *argv, env=used)
        sent = [json.loads(line) for line in (root / "reports").read_text().splitlines()]
        assert len(sent) == 1 and sent[0]["method"] == "pushed" and sent[0]["session_id"] == "session", sent
        result = sent[0]["args"]
        assert result.pop("op") == op, result
        return output, result

    def remotes():
        """Every ref of every fixture remote."""
        return {path.name: run(path, "git", "for-each-ref", "--format=%(refname) %(objectname)")
                for path in sorted((root / "remotes").iterdir())}

    def refused(name, why, then=(), fetched=None):
        """A plan that went stale after the review. Nothing reaches a remote and the split moves no bookmark.
        With fetched, jj read the remote first, and that fetch moved the bookmark forward to the remote's commit."""
        plan = rows[name]["push"]
        before = remotes()
        jj_repo = rows[name]["vcs"] == "jj"
        mark = commit_id(tree / name, plan["bookmark"]) if jj_repo else run(tree / name, "git", "rev-parse", "HEAD").strip()
        output, result = split(name, *then)
        # The report says apart a refusal that changed nothing and one whose fetch changed the bookmark.
        assert result == dict(done=0, current=0, code=1, stage=1, moved=2 if fetched else 0), (name, output, result)
        assert "Refused: " + why in output and "Nothing pushed here." in output, (name, output)
        assert ("The fetch changed bookmark" in output) == bool(fetched), (name, output)
        commands = [line for line in output.splitlines() if line.startswith("$ ")]
        assert commands == (["$ jj git fetch --remote origin --branch main"] if fetched else []), (name, output)
        assert "===" not in output.split("Stopping here.")[1], (name, output)
        assert remotes() == before, name
        now = commit_id(tree / name, plan["bookmark"]) if jj_repo else run(tree / name, "git", "rev-parse", "HEAD").strip()
        assert now == (fetched or mark), (name, mark, now)

    def stopped(output, result, stage, moved, code=None):
        """A split that stopped after the push command. No message denies a push on the exit status alone."""
        assert result["done"] == 0 and result["current"] == 0 and result["stage"] == stage and result["moved"] == moved, (output, result)
        assert result["code"] == code if code is not None else result["code"] != 0, (output, result)
        assert "Stopping here. Opening a shell." in output and "Nothing pushed" not in output and "did not take" not in output, output

    # A genuine rejection: the push command fails, and the remote itself confirms that its ref did not change.
    # The report says that the bookmark stays moved.
    before = remotes()
    plan = rows["rejected"]["push"]
    output, result = split("rejected", "behind.root")
    assert "fixture remote refuses this push" in output, output
    assert (f"refs/heads/main on origin is still at {plan['remote_commit']}. The remote did not change. "
            f"Bookmark main moved to {plan['commit']} here and stays there.") in output, output
    stopped(output, result, stage=3, moved=1)
    assert remotes() == before and commit_id(rejected, "main") == plan["commit"] != plan["local_commit"]
    assert "behind.root" not in output and commit_id(behind, "osx") == base
    before = remotes()
    plan = rows["git-reject"]["push"]
    output, result = split("git-reject")
    assert f"refs/heads/main on origin is still at {plan['remote_commit']}. The remote did not change." in output, output
    stopped(output, result, stage=3, moved=0)
    assert remotes() == before

    # A lost acknowledgement: the remote takes the push, and the push command ends with an error.
    # The split reads the remote and reports that the commit is there.
    for name, tool, moved in (("git-lost", "git", 0), ("jj-lost", "jj", 1)):
        plan = rows[name]["push"]
        output, result = split(name, faults={tool + "-push-exit": ""})
        assert f"Push landed: the push command failed (exit 75), but refs/heads/main on origin holds {plan['commit']}." in output, output
        stopped(output, result, stage=4, moved=moved, code=75)
        assert ref(name) == plan["commit"] != plan["remote_commit"], name
    assert run(git_lost, "git", "rev-parse", "origin/main").strip() == rows["git-lost"]["push"]["commit"]
    assert commit_id(jj_lost, "main@origin") == rows["jj-lost"]["push"]["commit"]
    # The same, and the remote cannot be read after the push. The outcome is unknown, not "nothing pushed".
    for name, tool, moved in (("git-blind", "git", 0), ("jj-blind", "jj", 1)):
        plan = rows[name]["push"]
        output, result = split(name, faults={tool + "-push-exit": "", tool + "-blind": ""})
        assert ("Push outcome unknown (exit 75): cannot read refs/heads/main from origin. "
                "Inspect the remote before you retry.") in output, output
        stopped(output, result, stage=6, moved=moved, code=75)
        assert ref(name) == plan["commit"], name

    # Git: the remote name changes to another repository between the last check and the push.
    # The push and the read after it use the approved URL, so the other repository gets nothing.
    plan = rows["git-race"]["push"]
    elsewhere = remote("git-race-other")
    output, result = split("git-race", faults={"git-before-push": f'"$real" remote set-url origin \'{elsewhere}\'\n'})
    assert result == dict(done=1, current=0, code=0, stage=0, moved=0), (output, result)
    assert f"-- {plan['url']} {plan['commit']}:refs/heads/main" in output, output
    assert ref("git-race") == plan["commit"] and remotes()["git-race-other.git"] == "", remotes()
    assert run(git_race, "git", "remote", "get-url", "origin").strip() == str(elsewhere)
    # Git: a rewrite rule that matches the approved URL would send the push elsewhere. The split refuses, then the plan.
    plan = rows["git-rewrite"]["push"]
    assert plan["url"] == url("git-rewrite") and plan["reason"] == "", plan
    elsewhere = remote("git-rewrite-other")
    for rule in ("insteadOf", "pushInsteadOf"):
        run(git_rewrite, "git", "config", f"url.{elsewhere}.{rule}", plan["url"])
        refused("git-rewrite", f"A url.*.insteadOf or pushInsteadOf rule of Git rewrites {plan['url']}.")
        assert report()["git-rewrite"]["push"]["reason"].startswith(
            f"A url.*.insteadOf or pushInsteadOf rule of Git rewrites {plan['url']}."), report()["git-rewrite"]
        run(git_rewrite, "git", "config", "--unset", f"url.{elsewhere}.{rule}")
    assert remotes()["git-rewrite-other.git"] == "" and report()["git-rewrite"]["push"] == plan

    # jj: another actor moves the bookmark between the last check and the push. The push reads the
    # pinned operation, so the remote gets the approved commit and not the later one.
    plan = rows["jj-race"]["push"]
    output, result = split("jj-race", faults={"jj-before-push": (
        '"$real" describe -m racing >/dev/null 2>&1 && "$real" bookmark set main -r @ >/dev/null 2>&1 || exit 70\n')})
    assert result == dict(done=1, current=0, code=0, stage=0, moved=0), (output, result)
    assert ref("jj-race") == plan["commit"] and commit_id(jj_race, "main") == commit_id(jj_race, "@") != plan["commit"], output
    # jj: the remote name changes to another repository between the last check and the push. jj cannot
    # fix the URL. The lease refuses the push there, and the split does not trust a read of the new URL.
    plan = rows["jj-url-race"]["push"]
    elsewhere = remote("jj-url-race-other")
    before = remotes()
    output, result = split("jj-url-race", faults={"jj-before-push": f'"$real" git remote set-url origin \'{elsewhere}\' || exit 70\n'})
    assert (f"Push outcome unknown (exit 1): remote origin no longer points to {plan['url']}, "
            "so the push can be in another repository. Inspect the remote before you retry.") in output, output
    stopped(output, result, stage=6, moved=1, code=1)
    assert remotes() == before and "$ jj git fetch" not in output.split("git push")[1], output

    # Git: one commit to one ref on one remote, whatever the push configuration says.
    side = ref("matching", "side")
    output, result = split("matching")
    plan = rows["matching"]["push"]
    assert result == dict(done=1, current=0, code=0, stage=0, moved=0), (output, result)
    # The approved URL goes to Git itself, for the push and for the read after it.
    assert (f"$ git push --no-follow-tags --recurse-submodules=no --force-with-lease=refs/heads/main:{plan['remote_commit']} "
            f"-- {plan['url']} {plan['commit']}:refs/heads/main") in output, output
    assert run(matching, "git", "rev-parse", "origin/main").strip() == plan["commit"]
    assert f"Verified: refs/heads/main on origin holds {plan['commit']}." in output, output
    assert ref("matching") == plan["commit"] and ref("matching", "side") == side != run(matching, "git", "rev-parse", "side").strip()
    assert remotes()["matching.git"].count("\n") == 2 and remotes()["matching-mirror.git"] == "", remotes()
    # The same reviewed plan again: the remote already holds the commit, and the report says so.
    output, result = split("matching")
    assert result == dict(done=1, current=1, code=0, stage=0, moved=0) and "$ git push" not in output, (output, result)
    assert f"Already current: refs/heads/main on origin holds {plan['commit']}. Nothing to push." in output, output

    # Git: HEAD moved after the review.
    newer = git_commit(git_stale, "after-review")
    refused("git-stale", f"HEAD is no longer {rows['git-stale']['push']['commit']}.", then=("branch",))
    assert run(git_stale, "git", "rev-parse", "HEAD").strip() == newer and ref("branch") != head
    run(git_stale, "git", "reset", "--hard", "HEAD~2")
    refused("git-stale", f"HEAD is no longer {rows['git-stale']['push']['commit']}.")
    run(git_stale, "git", "checkout", "-b", "elsewhere", rows["git-stale"]["push"]["commit"])
    refused("git-stale", "HEAD is no longer on branch main.")
    # The remote name points to another repository after the review.
    run(git_url, "git", "remote", "set-url", "--push", "origin", str(remote("git-url-other")))
    refused("git-url", f"Remote origin no longer pushes to {url('git-url')}.")
    run(jj_url, jj, "git", "remote", "set-url", "origin", str(remote("jj-url-other")))
    refused("jj-url", f"Remote origin no longer points to {url('jj-url')}.")
    # jj cannot read back a separate push URL, so the plan refuses such a remote.
    run(jj_url, jj, "git", "remote", "set-url", "origin", url("jj-url"))
    run(jj_url, jj, "git", "remote", "set-url", "origin", "--push", url("jj-url-other"))
    assert report()["jj-url"]["push"]["reason"].startswith("Remote origin has a separate push URL."), report()["jj-url"]
    # The remote ref moved after the review.
    advance("git-ref")
    refused("git-ref", f"refs/heads/main on origin is at {ref('git-ref')}, not at {rows['git-ref']['push']['remote_commit']} as reviewed.")
    advance("jj-ref")
    # jj reads the remote with a fetch of the one bookmark. The fetch moves main forward to the remote's commit.
    refused("jj-ref", f"refs/heads/main on origin is at {ref('jj-ref')}, not at {rows['jj-ref']['push']['remote_commit']} as reviewed.",
            fetched=ref("jj-ref"))
    assert ref("jj-ref") != rows["jj-ref"]["push"]["commit"]

    # jj, a plan that moves the bookmark: @- was rewritten after the review.
    run(stale_rewrite, jj, "describe", "-r", "@-", "-m", "rewritten after the review")
    refused("stale-rewrite", f"@- is no longer {rows['stale-rewrite']['push']['commit']}.")
    # jj, a plan that moves the bookmark: the bookmark went further after the review. It never moves back.
    change(stale_ahead, "after-review")
    run(stale_ahead, jj, "bookmark", "set", "main", "-r", "@-")
    further = commit_id(stale_ahead, "main")
    refused("stale-ahead", f"Bookmark main is no longer at {rows['stale-ahead']['push']['local_commit']}.")
    assert commit_id(stale_ahead, "main") == further != rows["stale-ahead"]["push"]["commit"]
    # jj, a plan that keeps the bookmark: a commit arrived on it after the review.
    change(keep_ahead, "after-review")
    run(keep_ahead, jj, "bookmark", "set", "main", "-r", "@-")
    refused("keep-ahead", f"Bookmark main is no longer at {rows['keep-ahead']['push']['local_commit']}.")
    # jj, a plan that keeps the bookmark under unfinished work: the commit was rewritten after the review.
    run(keep_rewrite, jj, "describe", "-r", "main", "-m", "rewritten after the review")
    refused("keep-rewrite", f"Bookmark main is no longer at {rows['keep-rewrite']['push']['local_commit']}.")

    # jj: another actor sent the approved commit to the remote. The fetch shows it, and no push runs.
    plan = rows["current"]["push"]
    run(current, "git", "--git-dir", run(current, jj, "git", "root").strip(), "push", plan["url"], plan["commit"] + ":refs/heads/main")
    output, result = split("current")
    assert result == dict(done=1, current=1, code=0, stage=0, moved=0), (output, result)
    assert "$ jj bookmark set" not in output and "$ jj git push" not in output and "$ git" not in output, output
    assert f"Already current: refs/heads/main on origin holds {plan['commit']}. Nothing to push." in output, output
    assert commit_id(current, "main") == plan["commit"]

    # The positive control: osx moves to @- and one commit reaches the remote. The remote itself confirms it.
    plan = rows["dotfiles"]["push"]
    assert plan["move"] and plan["count"] == 1 and plan["commit"] == commit_id(dotfiles, "@-") and ref("dotfiles", "osx") == plan["remote_commit"]
    output, result = split("dotfiles")
    assert result == dict(done=1, current=0, code=0, stage=0, moved=0), (output, result)
    fetch = "$ jj git fetch --remote origin --branch osx"
    # A jj repository runs jj commands only: the fetch before, the move, the push at the pinned operation,
    # and the fetch that reads the ref back.
    steps = [fetch, f"$ jj bookmark set osx -r {plan['commit']}", "$ jj --at-op=OPERATION git push --remote origin --bookmark osx", fetch]
    assert [re.sub(r"--at-op=[0-9a-f]{128}", "--at-op=OPERATION", line) for line in output.splitlines() if line.startswith("$ ")] == steps, output
    assert f"Verified: refs/heads/osx on origin holds {plan['commit']}." in output, output
    assert ref("dotfiles", "osx") == plan["commit"] == commit_id(dotfiles, "osx") == commit_id(dotfiles, "@-")
    assert remotes()["dotfiles.git"] == f"refs/heads/osx {plan['commit']}\n", remotes()["dotfiles.git"]

    output, result = split("behind.root", "moved", "branch")
    assert result == dict(done=3, current=0, code=0, stage=0, moved=0), (output, result)
    assert f"$ jj bookmark set osx -r {tip}" in output and " git push --remote origin --bookmark osx" in output, output
    assert "$ jj bookmark set main" not in output and "$ git push --no-follow-tags" in output, output
    for name, branch_name, commit in (("behind.root", "osx", tip), ("moved", "main", rows["moved"]["push"]["commit"]),
                                      ("branch", "main", rows["branch"]["push"]["commit"])):
        assert ref(name, branch_name) == commit, name
    assert commit_id(behind, "osx") == tip and commit_id(behind, "@-") == tip
    rows = report()
    for name in ("moved", "branch", "dotfiles", "matching"):
        assert rows[name]["ahead_count"] == (1 if name == "matching" else 0), rows[name]
    # The three commits of the other workspace remain, and the board says where they are.
    left = rows["behind.root"]
    assert left["ahead_count"] == 3 and left["push"]["reason"].startswith(
        "Bookmark osx at @- is already on origin. The local commits are on other heads."), left
    # After the rejected push the bookmark is ahead, so the next plan pushes it without a move.
    assert rows["rejected"]["push"]["reason"] == "" and not rows["rejected"]["push"]["move"], rows["rejected"]
    # Without the jj tool, a repository with a .jj directory gets no Git plan. A Git repository keeps its plan.
    git_commit(branch, "later")
    (home / "config/jeeves.json").write_text(json.dumps(dict(
        state_dir=str(root / "state"), repositories=dict(root=str(tree)), tools=dict(jj=str(tools / "absent")))))
    rows = report()
    assert rows["moved"]["error"] == "jj repository, but the jj tool is unavailable" and rows["moved"]["vcs"] == "", rows["moved"]
    assert rows["moved"]["push"]["reason"] != "" and rows["branch"]["push"]["reason"] == "" and rows["branch"]["vcs"] == "git", rows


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
