#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
"""Public process and storage contracts on synthetic homes."""
import fcntl
import re
import hashlib
from concurrent.futures import ThreadPoolExecutor
import datetime
import shutil
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import termios
import struct
import select
import signal
import time
import unittest

from plugin_consent_fixture import link

BINARY = str(Path(sys.argv.pop(1)).resolve())
PACKAGES = Path(sys.argv.pop(1)).resolve()
ROOT = Path(__file__).resolve().parents[1]
FAKE_BR = '''#!/usr/bin/env python3
import json, os, pathlib, sys, time
home = pathlib.Path.cwd()
assert (home / "fixture.json").is_file(), "wrong child cwd"
assert not any(k.startswith("PI_INTERCOM_") or k in ("PI_SESSION_ID", "PI_SESSION_FILE", "PI_PARENT_SESSION_ID", "CLAUDECODE", "JEEVES_DEPUTY") for k in os.environ), "identity leaked"
args = sys.argv[1:]
data = json.loads((home / "fixture.json").read_text())
if data.get("sleep"):
    (home / "child.pid").write_text(str(os.getpid()))
    if data.get("close_pipes"):
        os.close(1); os.close(2)
    time.sleep(data["sleep"])
if data.get("fail"): print("synthetic child error", file=sys.stderr); sys.exit(7)
if data.get("malformed"): print("not JSON"); sys.exit()
if "raw_response" in data: print(data["raw_response"]); sys.exit()
if args[0] == "create":
    (home / "created.json").write_text(json.dumps(args))
    print(json.dumps({"id": "fixture.1"})); sys.exit()
if args[:2] == ["comments", "add"]:
    source = pathlib.Path(args[args.index("--file")+1])
    assert source.stat().st_mode & 0o777 == 0o600
    text = source.read_text()
    assert "reply body" not in str(args)
    (home / "comment.json").write_text(json.dumps([args[2], text]))
    print(json.dumps({"id": 1})); sys.exit()
if args[0] in ("close", "update"):
    task = data["details"][args[1]]
    assert args[args.index("--actor")+1] == "Morgan"
    if args[0] == "close":
        assert args[args.index("--reason")+1] == "Closed from jeeves tasks"
        if data.get("blocked"): sys.exit("blocked")
        task["status"] = "closed"
    else:
        assert task["status"] == "closed"
        for n, arg in enumerate(args):
            if arg == "--remove-label": task["labels"].remove(args[n+1])
    (home / "fixture.json").write_text(json.dumps(data))
    print(json.dumps([task])); sys.exit()
if args[0] == "show":
    print(json.dumps([data.get("details", {}).get(args[1], {"id": args[1]})])); sys.exit()
if args[0] == "ready": key = "ready"
elif "epic" in args: key = "epics"
elif "jeeves:needs-you" in args: key = "needs"
elif "jeeves:needs-review" in args: key = "review"
elif "jeeves:inbox" in args: key = "inbox"
elif "jeeves:track" in args: sys.exit("unexpected legacy queue query")
elif "closed" in args: key = "closed"
elif "--deferred" in args: key = "inventory"
elif "--limit" in args: key = "all_active"
else: key = "active"
value = data.get(key, data.get("active", []) if key == "all_active" else [])
# As br does, list leaves out closed issues unless the status asks for them.
if key == "inventory": value = [t for t in value if t.get("status") != "closed"]
if key == "closed":
    value = [t for t in data.get("inventory", []) if t.get("status") == "closed"]
    if "--sort" in args: value.sort(key=lambda t: t.get(args[args.index("--sort")+1], ""), reverse=True)
    value = value[:int(args[args.index("--limit")+1]) or None]
print(json.dumps({"issues": value} if key == "inbox" else value))
'''


def issue(id, **extra):
    return dict(id=id, issue_type="task", assignee="", title="Synthetic task", **extra)


class CLI(unittest.TestCase):
    def setUp(self):
        self.linked = set()
        scratch = ROOT / ".agents/plans"
        scratch.mkdir(parents=True, exist_ok=True)
        self.temp = tempfile.TemporaryDirectory(prefix="cli-", dir=scratch)
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.home = self.root / "home with spaces"
        (self.home / "config").mkdir(parents=True)
        self.state = self.root / "state"
        self.state.mkdir()
        tools = self.root / "tools"
        tools.mkdir()
        br = tools / "br"
        br.write_text(FAKE_BR)
        br.chmod(0o755)
        self.env = {k: v for k, v in os.environ.items() if not k.startswith(("JEEVES_", "REX_"))}
        self.env.update(JEEVES_NO_UPDATE_CHECK="1", PATH=str(tools) + os.pathsep + self.env["PATH"],
                        JEEVES_HOME=str(self.home), HOME=str(self.root), TMPDIR=str(self.root), XDG_CONFIG_HOME='',
                        PI_SESSION_ID="synthetic", PI_INTERCOM_TEST="synthetic", CLAUDECODE="synthetic")
        self.config = {"state_dir": str(self.state)}
        self.save_config()
        self.seed()

    def save_config(self):
        (self.home / "config/jeeves.json").write_text(json.dumps(self.config))

    def seed(self, **data):
        (self.home / "fixture.json").write_text(json.dumps(data))
    def resolve_cmd(self, args):
        if args and args[0] in ("spring-clean", "session-learning"):
            spring = args[0] == "spring-clean"
            package = "spring_cleaning" if spring else "session_learning"
            if package not in self.linked:
                link(BINARY, self.root, PACKAGES/package)
                self.linked.add(package)
            return [BINARY, "plugin", "run", package, *(["inventory"] if spring else []), *args[1:]]
        return [BINARY, *args]

    def run_cli(self, *args, code=0, env=None, **kwargs):
        result = subprocess.run(self.resolve_cmd(args), env=env or self.env,
                                capture_output=True, timeout=15, **kwargs)
        self.assertEqual(code, result.returncode, (result.stderr or result.stdout).decode(errors="replace")[:1000])
        return result.stdout


    def test_coordination_writes(self):
        brief = ("brief", "write", "--stdin", "--task")
        self.assertEqual(self.state / "tasks/work.1/attempt-1.md",
                         Path(self.run_cli(*brief, "work.1", input=b"first").decode().strip()))
        deputy = dict(self.env, JEEVES_DEPUTY="alpha")
        self.run_cli(*brief, "work.1", "--attempt", "2", env=deputy, input=b"second")
        path = self.state / "deputies/alpha/tasks/work.1/attempt-2.md"
        self.assertEqual(b"second", path.read_bytes())
        self.assertEqual(0o600, path.stat().st_mode & 0o777)
        self.run_cli(*brief, "../escape", input=b"bad", code=2)
        self.run_cli(*brief, "work", "--attempt", "0", input=b"bad", code=2)
        (self.state / "tasks/link").symlink_to(self.root)
        self.run_cli(*brief, "link", input=b"bad", code=1)
        self.assertFalse((self.root / "attempt-1.md").exists())
        handoff = ("handoff", "write", "--stdin")
        self.run_cli(*handoff, input=b"main")
        self.run_cli(*handoff, input=b"deputy", env=deputy)
        self.run_cli(*handoff, input=b"  ", code=1)
        self.run_cli(*handoff, input=b"worker", env=dict(self.env, JEEVES_WORKER_NAME="editor"), code=1)
        folder = self.home / "projects/jeeves"
        self.assertEqual(b"main", (folder / "handoff.md").read_bytes())
        self.assertEqual(b"deputy", (folder / "handoff-alpha.md").read_bytes())
        target = self.root / "target"
        (folder / "handoff-beta.md").symlink_to(target)
        self.run_cli(*handoff, input=b"unsafe", env=dict(self.env, JEEVES_DEPUTY="beta"), code=1)
        self.assertFalse(target.exists())

    def test_home_commit_git(self):
        self.check_home_commit(False)

    @unittest.skipUnless(shutil.which("jj"), "jj not installed")
    def test_home_commit_jj(self):
        self.check_home_commit(True)

    def check_home_commit(self, jj):
        self.env.update(JJ_USER="Fixture", JJ_EMAIL="fixture@example.invalid",
                        GIT_AUTHOR_NAME="Fixture", GIT_AUTHOR_EMAIL="fixture@example.invalid",
                        GIT_COMMITTER_NAME="Fixture", GIT_COMMITTER_EMAIL="fixture@example.invalid")
        def vcs(*args):
            return subprocess.check_output(["jj" if jj else "git", *args], cwd=self.home, env=self.env, stderr=subprocess.PIPE)
        def last():
            if jj:
                return set(vcs("diff", "-r", "@-", "--name-only").decode().splitlines())
            return set(vcs("show", "--pretty=", "--name-only", "HEAD").decode().splitlines())
        if jj:
            vcs("git", "init", "--colocate")
        else:
            vcs("init")
            vcs("add", "fixture.json")
        (self.home / ".beads").mkdir()
        (self.root / "tools/br").write_text('#!/bin/sh\n[ "$*" = "sync --flush-only" ] || exit 1\necho exported > .beads/issues.jsonl\n')
        (self.state / "deputies/alpha").mkdir(parents=True)
        (self.state / "deputies/alpha/projects.json").write_text('{"projects":["atlas"]}')
        deputy = dict(self.env, JEEVES_DEPUTY="alpha")
        self.run_cli("handoff", "write", "--stdin", env=deputy, input=b"deputy")
        self.run_cli("handoff", "write", "--stdin", input=b"manager")
        (self.home / "projects/atlas").mkdir()
        (self.home / "projects/atlas/progress.md").write_text("deputy work")
        (self.home / "projects/INDEX.md").write_text("index")
        cmd = ("home", "commit")
        self.run_cli(*cmd, "projects/atlas/progress.md", code=1)
        for bad in ("projects/INDEX.md", "projects/jeeves/handoff.md", "../outside", "projects/atlas/*"):
            self.run_cli(*cmd, bad, env=deputy, code=1)
        self.run_cli(*cmd, "--message", "docs: record handoff", "projects/jeeves/handoff.md")
        self.assertEqual({"projects/jeeves/handoff.md"}, last())
        self.run_cli(*cmd, env=deputy)
        self.assertEqual({"projects/atlas/progress.md", "projects/jeeves/handoff-alpha.md"}, last())
        self.assertFalse((self.home / ".beads/issues.jsonl").exists())
        self.run_cli(*cmd)
        self.assertEqual({"projects/INDEX.md", ".beads/issues.jsonl"}, last())
        self.assertIn(b"No owned changes", self.run_cli(*cmd))
        (self.home / "projects/INDEX.md").unlink()
        self.run_cli(*cmd)
        self.assertEqual({"projects/INDEX.md"}, last())
        target = self.root / "outside"
        (self.home / ".beads/issues.jsonl").unlink()
        (self.home / ".beads/issues.jsonl").symlink_to(target)
        self.run_cli(*cmd, code=1)
        self.assertFalse(target.exists())
        if not jj:
            self.assertEqual(b"fixture.json\n", vcs("diff", "--cached", "--name-only"))

    def test_guard_audit_and_enforcement(self):
        def guard(role, event, *flags, program="claude"):
            return json.loads(self.run_cli("guard", "--role", role, "--program", program, *flags,
                                           input=json.dumps(event).encode()))

        def claude(tool, **args):
            return dict(tool_name=tool, tool_input=args, cwd=str(self.home))

        project = self.root / "home with spaces-other"
        project.mkdir()
        (self.home / "link").symlink_to(project)
        (self.home / "dangling").symlink_to(project / "new")
        outside = claude("Write", file_path=str(project / "private"), content="never-log")
        launch = claude("Bash", command="claude auto-mode --help")
        for _ in range(2):
            self.assertEqual({}, guard("manager", outside))
        self.assertEqual({}, guard("worker", launch))
        self.assertEqual({}, guard("worker", claude("never-log")))
        log = self.state / "guard.jsonl"
        self.assertEqual(0o600, log.stat().st_mode & 0o777)
        self.assertNotIn("never-log", log.read_text())
        self.assertEqual(["ROLE TOOL RULE COUNT", "manager write A 2", "worker bash B 1", "worker other none 1"],
                         self.run_cli("guard", "report").decode().splitlines())
        self.assertEqual("deny", guard("manager", outside, "--enforce")["hookSpecificOutput"]["permissionDecision"])
        self.config.update(guard_enforce=True, log_dir=str(self.root / "logs"))
        self.save_config()
        for path in ("projects/new", str(self.state / "new"), str(self.root / "logs/new")):
            self.assertEqual({}, guard("manager", claude("Edit", file_path=path)))
        for path in ("link/new", "dangling", "../escape", ""):
            self.assertIn("hookSpecificOutput", guard("deputy", claude("Edit", file_path=path)))
        for role in ("worker", "reviewer"):
            self.assertEqual({}, guard(role, outside))
            self.assertIn("hookSpecificOutput", guard(role, outside, "--read-only"))
        agy = dict(toolCall=dict(name="write_file", args=dict(Path=str(self.home / "file"))))
        self.assertEqual("deny", guard("watchdog", agy, program="agy")["decision"])
        self.assertEqual({}, guard("manager", agy, program="agy"))
        for tool in ("invoke_subagent", "run_workflow", "swarm"):
            self.assertEqual("deny", guard("worker", dict(toolCall=dict(name=tool)), program="agy")["decision"])
        self.assertIn("hookSpecificOutput", guard("reviewer", claude("Agent")))
        self.assertTrue(guard("worker", dict(toolName="bash", input=dict(command="/bin/pi task")), program="pi")["block"])
        for params in (dict(command="claude task"), dict(spawn=dict(agent="pi", prompt="never-log"))):
            self.assertTrue(guard("worker", dict(toolName="interactive_shell", input=params), program="pi")["block"])
        self.assertEqual({}, guard("manager", dict(toolName="interactive_shell", input=dict(sessionId="monitor")), program="pi"))
        for command in ("claude auto-mode --help", "agy", "env FOO=1 codex task", "echo ok && pi -p never-log",
                        "'/opt/agent tools/claude' task", "/bin/sh -c 'codex task'"):
            self.assertIn("jeeves worker launch", guard("manager", claude("Bash", command=command))["hookSpecificOutput"]["permissionDecisionReason"])
        for command in ("claude --help", "pi --version", "jeeves worker launch", "echo claude"):
            self.assertEqual({}, guard("manager", claude("Bash", command=command)))
        for sensitive in ("never-log", "auto-mode", str(project)):
            self.assertNotIn(sensitive, log.read_text())

    def test_redirected_streams_and_closed_stdout(self):
        for command in ([BINARY], [PACKAGES/"spring_cleaning/bin/inventory", "inventory"], [PACKAGES/"session_learning/bin/learning", "extract"]):
            with self.subTest(command=command):
                path = self.root / "redirected"
                with path.open("wb", buffering=0) as stream:
                    stream.write(b"prefix\n")
                    expected = b"prefix\n"
                    for flag in ("--help", "--unknown"):
                        result = subprocess.run([*command, flag], capture_output=True, env=self.env, timeout=10)
                        expected += result.stdout + result.stderr
                        subprocess.run([*command, flag], stdout=stream, stderr=stream, env=self.env, timeout=10)
                self.assertEqual(expected, path.read_bytes())
                reader, writer = os.pipe()
                os.close(reader)
                with os.fdopen(writer, "wb") as pipe:
                    result = subprocess.run([*command, "--help"], stdout=pipe, stderr=subprocess.PIPE, env=self.env, timeout=10)
                self.assertEqual((0, b""), (result.returncode, result.stderr))

    def test_remote_failure_preserves_child_stderr_in_redirected_file(self):
        ssh = self.root / "fake-ssh"
        ssh.write_text("#!/bin/sh\nprintf 'synthetic transport failure\\n' >&2\nexit 23\n")
        ssh.chmod(0o755)
        env = dict(self.env, JEEVES_HOST="synthetic.invalid", JEEVES_REMOTE_BIN="/synthetic/jeeves", JEEVES_HOME="/synthetic/home with spaces", JEEVES_SSH=str(ssh))
        expected = b"synthetic transport failure\njeeves: remote command failed: exit status 23; no local fallback; inspect remote effects and ledger before retrying; do not blindly duplicate a filing\n"
        with self.subTest(binary=BINARY):
            path = self.root / "redirected-stderr"
            with path.open("wb") as stderr:
                result = subprocess.run([BINARY, "tasks"], env=env, stdout=subprocess.PIPE, stderr=stderr, timeout=10)
            self.assertEqual(1, result.returncode)
            self.assertEqual(b"", result.stdout)
            self.assertEqual(expected, path.read_bytes())
            with path.open("wb") as stdout:
                stdout.write(b"existing output\n")
                stdout.flush()
                result = subprocess.run([BINARY, "--help"], env=self.env, stdout=stdout, stderr=subprocess.PIPE, timeout=10)
            self.assertEqual(0, result.returncode, result.stderr)
            self.assertTrue(path.read_bytes().startswith(b"existing output\nUsage: jeeves"))

    def test_extract_redaction_boundaries_and_unicode_blank_messages(self):
        source = self.root / "sessions"
        source.mkdir()
        cases = [
            ("a.keyboard then b.key", "[sensitive line omitted]"),
            ("Bearer\fopaque", "[sensitive line omitted]"),
            ("Bearer\ropaque", "[sensitive line omitted]"),
            ("Bearer\vopaque", "Bearer\vopaque"),
            ("accountnozzle routingnotice", "accountnozzle routingnotice"),
            ("accountno_ routingno_", "accountno_ routingno_"),
            ("accountno!", "[sensitive line omitted]"),
            ("a.key_", "a.key_"),
            ("\u0085\u00a0\u1680\u2000\u2028\u2029\u202f\u205f\u3000", None),
            ("a" * 48 + "-", "[opaque value omitted]-"),
            ("+" + "a" * 48, "+[opaque value omitted]"),
            ("ghp_" + "Ab7Q" * 4 + "-", "[TOKEN]-"),
            ("prefix-" + "ghp_" + "Ab7Q" * 12, "prefix-[TOKEN]"),
            ("1://alice:opaque@host", "1://alice:opaque@host"),
            ("https://alice:@host", "https://alice:@host"),
            ("https://alice:opaque value@host", "https://alice:opaque value@host"),
            ("https://alice\v:opaque@host", "[sensitive line omitted]"),
            ("-----BEGIN invalid-----\n-----BEGIN RSA PRIVATE KEY-----\nbody\n-----END RSA PRIVATE KEY-----", "-----BEGIN invalid-----\n[PRIVATE KEY REMOVED]"),
            ("a " * 40000, "a " * 4000 + "\n[TRUNCATED]"),
        ]
        record = lambda value: dict(timestamp="2026-01-01T01:00:00Z", message=dict(role="user", content=value))
        (source / "synthetic.jsonl").write_text("".join(json.dumps(record(value)) + "\n" for value, _ in cases))
        args = ("session-learning", "extract", "--since", "2026-01-01T00:00:00Z", "--until", "2026-01-02T00:00:00Z", "--pi-root", str(source))
        with self.subTest(binary=BINARY):
            out = self.root / "extract"
            self.run_cli(*args, "--out", str(out))
            inventory = json.loads((out / "inventory.json").read_text())
            digest = json.loads(Path(inventory["files"][0]["digest"]).read_text())
            self.assertEqual([(n + 1, expected) for n, (_, expected) in enumerate(cases) if expected is not None], [(m["line"], m["text"]) for m in digest["messages"]])

    @unittest.skipUnless(hasattr(os, "wait4"), "requires child memory accounting")
    def test_extract_streams_unselected_records_with_bounded_memory(self):
        source = self.root / "large-sessions"
        source.mkdir()
        record = json.dumps(dict(timestamp="2025-01-01T00:00:00Z", unused="x" * 1000)) + "\n"
        with (source / "unselected.jsonl").open("w") as f:
            for _ in range(32768):
                f.write(record)
        with self.subTest(binary=BINARY):
            out = self.root / "stream"
            entry = [PACKAGES/"session_learning/bin/learning"]
            with subprocess.Popen([*entry, "extract", "--since", "2026-01-01T00:00:00Z", "--until", "2026-01-02T00:00:00Z", "--pi-root", str(source), "--out", str(out)], env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as child:
                _, status, usage = os.wait4(child.pid, 0)
                child.returncode = os.waitstatus_to_exitcode(status)
                stdout, stderr = child.communicate()
                self.assertEqual(0, child.returncode, stderr)
            peak = usage.ru_maxrss * (1 if sys.platform == "darwin" else 1024)
            self.assertLess(peak, 64 * 1024 * 1024, "unselected transcript retained in memory")
            self.assertEqual([], json.loads((out / "inventory.json").read_text())["files"])

    def test_transcript_budget_starts_four_workers_and_merges_in_priority_order(self):
        tree = self.root / "repositories"
        tree.mkdir()
        self.config["repositories"] = {"root": str(tree)}
        self.save_config()
        source = self.root / ".pi/agent/sessions"
        source.mkdir(parents=True)
        token = "ghp_" + "Ab7Q" * 6
        paths = []
        for n in range(8):
            path = source / f"source-{n}.jsonl"
            path.write_text(json.dumps(dict(text=token + " ordinary prose " * 200000)) + "\n")
            os.utime(path, (1800000000 + n, 1800000000 + n))
            paths.append(path)
        with self.subTest(binary=BINARY):
            data = json.loads(self.run_cli("spring-clean", "--section", "credentials", "--credential-budget", "200ms"))
            summary = data["summaries"]["credentials"]
            self.assertEqual(8, summary["files_total"])
            self.assertGreaterEqual(summary["files_attempted"], 4, "budget scan serialized behind its first source")
        # Small records make the merge contract independent of machine speed.
        for path in paths:
            path.write_text(token + "\n")
            n = paths.index(path)
            os.utime(path, (1800000000 + n, 1800000000 + n))
        actual = json.loads(self.run_cli("spring-clean", "--section", "credentials"))
        self.assertEqual(8, actual["sections"]["credentials"][0]["count"])
        self.assertEqual([str(p) for p in reversed(paths[3:])], [loc["file"] for loc in actual["sections"]["credentials"][0]["locations"]])

    def test_credential_pattern_whitespace_and_precedence(self):
        import hashlib
        (self.root / "repositories").mkdir()
        self.config["repositories"] = {"root": str(self.root / "repositories")}
        self.save_config()
        source = self.root / ".pi/agent/sessions/boundaries.jsonl"
        source.parent.mkdir(parents=True)
        value = "Ab7QCd8REf9SGh0T"
        github = "ghp_" + "Ab7Q" * 6
        cases = [
            ("https://alice:" + value + "@host", "url_password", value),
            ("1https://alice:" + value + "@host", "url_password", value),
            ("_https://alice:" + value + "@host", "url_password", value),
            ("https://alice:\f" + value + "@host", None, None),
            ("https://alice:\v" + value + "@host", "url_password", "\v" + value),
            ("API_KEY=" + value + "\fIj1UKl2V", "named_secret", value),
            ("https://alice:" + github + "@host", "github_token", github),
            ("AKIA" + "A7Q9" * 4 + "_", None, None),
            ("glpat-" + "Ab7Q" * 5 + "-", "gitlab_token", "glpat-" + "Ab7Q" * 5),
            ("xoxb-" + "Ab7Q" * 4 + "-", "slack_token", "xoxb-" + "Ab7Q" * 4),
            ("sk-ant-" + "Ab7Q" * 4 + "-", "api_key", "sk-ant-" + "Ab7Q" * 4),
            ("sk-" + "Ab7Q" * 4 + "-sk-" + "Cd8R" * 4, "api_key", "sk-" + "Ab7Q" * 4 + "-sk-" + "Cd8R" * 4),
        ]
        private = "-----BEGIN RSA PRIVATE KEY-----\n-----BEGIN EC PRIVATE KEY-----\nbody\n-----END EC PRIVATE KEY-----"
        cases.extend([
            (json.dumps({"1_API_KEY": value}), None, None),
            (json.dumps({"foo.bar_key": value}), None, None),
            (json.dumps({"API_KEY": "Abcdefghijklmno12"}), "named_secret", "Abcdefghijklmno12"),
            (json.dumps({"API_KEY": "ab12__cd34_ef56_gh78"}), "named_secret", "ab12__cd34_ef56_gh78"),
            (json.dumps({"text": private}), "private_key", private),
            (json.dumps({"text": "-----BEGIN RSA PRIVATE KEY-----\nbody\n-----END invalid----- PRIVATE KEY-----"}), None, None),
        ])
        for text, kind, match in cases:
            source.write_text(text + "\n")
            with self.subTest(text=text):
                rows = json.loads(self.run_cli("spring-clean", "--section", "credentials"))["sections"]["credentials"]
                expected = [] if kind is None else [(kind, hashlib.sha256(match.encode()).hexdigest()[:16])]
                self.assertEqual(expected, [(r["type"], r["fingerprint"]) for r in rows])

    def test_credential_jwt_trailing_punctuation_fingerprint(self):
        import hashlib
        self.config["repositories"] = {"root": str(self.root / "repositories")}
        (self.root / "repositories").mkdir()
        self.save_config()
        token = "eyJAb7QCd8R.Ef9SGh0T.Ij1UKl2V"
        source = self.root / ".pi/agent/sessions/jwt.jsonl"
        source.parent.mkdir(parents=True)
        source.write_text(token + "-\n")
        with self.subTest(binary=BINARY):
            data = json.loads(self.run_cli("spring-clean", "--section", "credentials"))
            rows = data["sections"]["credentials"]
            self.assertEqual([("jwt", hashlib.sha256(token.encode()).hexdigest()[:16])], [(r["type"], r["fingerprint"]) for r in rows])

    def test_duration_truncates_each_component_to_nanoseconds(self):
        self.config["repositories"] = {"root": str(self.root / "repositories")}
        (self.root / "repositories").mkdir()
        self.save_config()
        for value in ("0.1ns", "0.9ns0.9ns", "0.0000000001s", "-0.1ns"):
            with self.subTest(value=value):
                args = ("spring-clean", "--section", "credentials", "--since=" + value)
                result = subprocess.run(self.resolve_cmd(args), env=self.env, capture_output=True, timeout=10)
                self.assertEqual((2, b"", b"spring_cleaning inventory: since must be a positive duration\n"), (result.returncode, result.stdout, result.stderr))

    def test_beads_empty_response_diagnostics(self):
        for response in ("{}", '{"issues":null}', "null", '"not an array"', "[1]"):
            self.seed(raw_response=response)
            with self.subTest(response=response):
                result = subprocess.run([BINARY, "tasks", "--json"], env=self.env, capture_output=True, timeout=10)
                self.assertEqual((1, b'{"status":"runtime_error","message":"unexpected Beads ready/list response"}\n', b""), (result.returncode, result.stdout, result.stderr))

    def test_beads_json_null_fields_default_cleanly(self):
        self.seed(ready=[{"id": "ready-1", "title": "Null fields", "issue_type": "task", "assignee": None, "labels": None}])
        rows = json.loads(self.run_cli("tasks", "--json"))
        self.assertEqual("ready-1", rows["ready"][0]["id"])
        self.assertEqual("", rows["ready"][0]["assignee"])

    def test_filesystem_errors_keep_operation_path_and_reason(self):
        missing = self.root / "missing home"
        self.config["repositories"] = {"root": str(self.root / "src")}
        self.save_config()
        unconfigured = self.root / "unconfigured"
        unconfigured.mkdir()
        not_directory = self.root / "not a directory"
        not_directory.write_text("regular file")
        cases = [
            (("--home", str(unconfigured), "tasks"), f"jeeves: invalid Jeeves home config: stat {unconfigured / 'config/jeeves.json'}: no such file or directory"),
            (("--home", str(not_directory), "tasks"), f"jeeves: invalid Jeeves home config: stat {not_directory / 'config/jeeves.json'}: not a directory"),
            (("--home", str(missing), "tasks"), f"jeeves: invalid Jeeves home: lstat {missing}: no such file or directory"),
            (("spring-clean",), f"spring_cleaning inventory: lstat {self.root / 'src'}: no such file or directory"),
        ]
        for args, message in cases:
            with self.subTest(args=args):
                result = subprocess.run(self.resolve_cmd(args), env=self.env, capture_output=True, timeout=15)
                self.assertEqual(1, result.returncode)
                self.assertEqual(b"", result.stdout)
                self.assertEqual(f"{message}\n".encode(), result.stderr)
        # A source root that does not exist yet is an empty tree for the core boards, not an error.
        (self.home / ".beads").mkdir()
        (self.home / ".beads/issues.jsonl").write_text("")
        rows = json.loads(self.run_cli("local-changes", "--json"))["repositories"]
        self.assertEqual([(str(self.home), "not a jj or Git repository")], [(r["path"], r["error"]) for r in rows])
        for tool in (str(self.root / "missing tool"), "synthetic-unavailable-tool"):
            self.config["tools"] = {"br": tool}
            self.save_config()
            detail = f"fork/exec {tool}: no such file or directory" if "/" in tool else f'exec: "{tool}": executable file not found in $PATH'
            with self.subTest(tool=tool):
                result = subprocess.run([BINARY, "tasks"], env=self.env, capture_output=True, timeout=15)
                self.assertEqual(1, result.returncode)
                self.assertEqual(b"", result.stdout)
                self.assertEqual(f"jeeves: {tool}: {detail}; inspect before retrying\n".encode(), result.stderr)

    def test_watchdog_progress_and_feedback(self):
        self.housekeeping_fixture()
        task = dict(issue("alpha"), assignee="jeeves", status="in_progress")
        self.seed(active=[task])
        runs = self.state/"workers/runs"
        self.claim("w", "session", os.getpid())
        receipt = json.loads((runs/"w.json").read_text())
        receipt.update(coordinator="Jeeves", task_id="alpha", cwd=str(self.root), generation=3, attached_at=time.time(),
                       phase="launched", terminal=dict(backend="rex"))
        (runs/"w.json").write_text(json.dumps(receipt))
        self.run_cli("watch", "--checks", "2", "--interval", "0", "--watchdog-interval", "0")
        self.assertFalse((self.state/"watchdog.json").exists())
        progress = self.state/"progress.json"
        fact, = json.loads(progress.read_text())
        self.assertEqual("", fact["suspect"])
        self.assertTrue(fact["attached"])
        (self.root/".jj").mkdir()
        (self.root/"tools/jj").write_text(f"#!{sys.executable}\nprint('a'*40)\n")
        self.run_cli("watch", "--checks", "1")
        (self.root/"tools/jj").write_text(f"#!{sys.executable}\nprint('b'*40)\n")
        self.run_cli("watch", "--checks", "1")
        self.assertEqual("grown", json.loads(progress.read_text())[0]["suspect"])
        receipt["claim"]["started"] = "different process"
        (runs/"w.json").write_text(json.dumps(receipt))
        self.run_cli("watch", "--checks", "1")
        self.assertEqual("gone", json.loads(progress.read_text())[0]["suspect"])
        for command in ("tasks", "overview"):
            worker, = json.loads(self.run_cli(command, "--json"))["workers"]
            self.assertEqual(("failed", 3), (worker["attention_state"], worker["generation"]))
        for rev, vote in (("ab", "--noise"), ("ab", "--useful"), ("cd", "--noise")):
            self.run_cli("watchdog", "ack", "alpha", rev, "stall-or-drift", vote)
        stats = json.loads(self.run_cli("watchdog", "stats"))["categories"]
        self.assertEqual(.5, next(c["useful_share"] for c in stats if c["category"]=="stall-or-drift"))

    def test_daily_cockpit(self):
        import pty
        for name in (b"report, overview", b"artifacts, artifact"):
            self.assertNotIn(name, self.run_cli("--help"))
            self.assertIn(name, self.run_cli("help", "agent"))
        self.housekeeping_fixture()
        path = Path(self.env["JEEVES_TEST_REX"])
        creator = "org.jeeves.cockpit"
        blocks = [dict(block_id="shell")]
        state = dict(sessions=dict(s=dict(label="test", windows=[
            dict(window_id="w", layers=[dict(blocks=blocks)])])))
        self.env.update(REX_SESSION_ID="s", REX_BLOCK_ID="shell", REX_CLIENT_ID="client:desk")
        master, slave = pty.openpty()
        self.addCleanup(os.close, master)
        self.addCleanup(os.close, slave)

        def invoke(*args, command="tasks"):
            path.write_text(json.dumps(state))
            result = subprocess.run([BINARY, command, *args], stdout=slave,
                                    stderr=subprocess.PIPE, env=self.env, timeout=10)
            self.assertEqual((0, b""), (result.returncode, result.stderr))
            return {c[-2]: json.loads(c[-1]) for c in json.loads(path.read_text()).get("calls", [])
                    if "api" in c}

        self.assertNotIn("session.new_window", invoke())
        state["creators"] = [dict(name=creator, host_id="local", flavors=[dict(flavor=creator+".board")])]
        self.assertEqual({}, invoke("--plain"))
        self.assertEqual({}, invoke("--json"))
        self.env.pop("REX_SESSION_ID")
        self.env.pop("REX_BLOCK_ID")
        self.env["REX_BLOCK"] = "shell"
        for command, args, name in [("tasks", [], "Tasks"), ("projects", [], "Projects"), ("projects", ["demo"], "demo"),
                                    ("unread", [], "Unread"), ("status", [], "Tasks"),
                                    ("housekeeping", [], "Housekeeping"), ("local-changes", [], "Local Changes")]:
            with self.subTest(command=command, args=args):
                calls = invoke(*args, command=command)
                window = calls["session.new_window"]
                self.assertTrue(window["focus"])
                self.assertEqual("s", window["session_id"])
                self.assertEqual("Jeeves: " + name, window["window_label"])
                block = window["layout"]["block"]
                self.assertEqual(window["window_label"], block["label"])
                self.assertEqual(creator + ".board", block["flavor"])
                options = block["options"]
                self.assertTrue(options["dedicated"])
                self.assertEqual(command, options["command"])
                self.assertEqual("client:desk", options["client_id"])
                self.assertEqual(("s", "w", "shell"), tuple(options["source_" + key + "_id"]
                                                           for key in ("session", "window", "block")))
                self.assertEqual(dict(client_id="client:desk", action="session.select",
                                      args=dict(session_id="s", window_id="new-tab")), calls["client.perform"])
                if command == "tasks":
                    self.assertEqual("work", options["view"])
                self.assertEqual(dict(session_id="s", block_id="new-board"), calls["session.focus_block"])
                self.assertNotIn("session.set_window_label", calls)
                self.assertNotIn("session.new_split", calls)
        self.env.pop("REX_CLIENT_ID")
        blocks.append(dict(block_id="board", creator_name=creator, flavor=creator+".board"))
        calls = invoke()
        self.assertIn("session.new_window", calls)
        self.assertNotIn("block.method", calls)
        self.assertEqual({"session_id": "s", "kinds": ["app"]}, calls["client.list"])
        self.assertEqual("second", calls["client.perform"]["client_id"])
        self.assertEqual("new-board", calls["session.focus_block"]["block_id"])

        # A filtered launch gets its own tab title. Unfiltered launches keep the board names.
        entry = "ab" * 32
        # One entry: note prints the ID, and the tab is named after the project and the kind of entry.
        (self.home / "projects").mkdir(exist_ok=True)
        (self.home / "projects/INDEX.md").write_text("| Project | Unread | News |\n|---|---|---|\n")
        update = json.loads(self.run_cli("note", "demo", "--title", "Demo", "--json", input=b"Shipped the parser."))
        choice = json.loads(self.run_cli("note", "demo", "--decision", "--json", input=b"NEEDS YOU: choose a port."))
        self.assertEqual(("added", "progress", "projects/demo/progress.md"), (update["result"], update["kind"], update["path"]))
        self.assertEqual(("demo", "decisions", "projects/demo/decisions.md"), (choice["project"], choice["kind"], choice["path"]))
        dedicated = [
            ("unread", ["demo", "--needs-you", "--task", "demo-3qm.331"], "demo · demo-3qm.331",
             dict(command="unread", project="demo", needs_you=True, task="demo-3qm.331", entry="")),
            ("unread", ["--task", "3qm.33"], "Unread · 3qm.33", dict(command="unread", project="", task="3qm.33")),
            ("unread", ["demo", "--entry", update["entry_id"]], "demo · progress " + update["entry_id"][:8],
             dict(command="unread", view="reports", project="demo", entry=update["entry_id"], task="", decisions=True, needs_you=False)),
            # No project and no --decisions: the entry is found in decisions.md of its own project.
            ("unread", ["--entry", choice["entry_id"]], "demo · decision " + choice["entry_id"][:8],
             dict(command="unread", view="reports", project="demo", entry=choice["entry_id"], decisions=True)),
            ("unread", ["demo", "--needs-you"], "demo · needs you", dict(command="unread", needs_you=True, task="")),
            ("projects", ["demo", "--task", "demo-3qm.331"], "demo · demo-3qm.331",
             dict(command="unread", view="reports", decisions=True, project="demo", task="demo-3qm.331")),
            ("projects", ["demo", "--needs-you"], "demo · needs you", dict(command="unread", decisions=True, needs_you=True)),
            ("tasks", ["--task", "demo-pwfw.185"], "Tasks · demo-pwfw.185", dict(command="tasks", view="work", task="demo-pwfw.185")),
            ("tasks", ["--project", "demo"], "Tasks · demo", dict(command="tasks", project="demo", needs_you=False)),
            ("tasks", ["--project", "demo-harness", "--needs-you"], "Tasks · demo-harness · needs you",
             dict(project="demo-harness", needs_you=True)),
        ]
        labels = set()
        for command, args, name, expected in dedicated:
            with self.subTest(command=command, args=args):
                calls = invoke(*args, command=command)
                window = calls["session.new_window"]
                label = "Jeeves: " + name
                labels.add(label)
                self.assertEqual((label, label), (window["window_label"], window["layout"]["block"]["label"]))
                options = window["layout"]["block"]["options"]
                self.assertEqual(label, options["target"])
                self.assertEqual(expected, {k: options[k] for k in expected})
                # The reuse key is the exact target: whole IDs and scope flags, not the short title.
                self.assertEqual("|".join([options["command"], options["project"], options["task"], options["entry"],
                                           "needs-you" if options["needs_you"] else "",
                                           "decisions" if options["decisions"] else ""]), options["key"])
                # The plain board is a different decision. It answers, but it is not reused.
                self.assertEqual("summary", calls["block.method"]["method"])
        self.assertEqual(len(dedicated) - 2, len(labels))
        # An unknown entry opens no empty tab. On a terminal it prints the reason.
        self.assertNotIn("session.new_window", invoke("demo", "--entry", entry, command="unread"))
        self.assertIn(b"No unread entry has this ID", os.read(master, 65536))
        for command, args, name in (("unread", ["--needs-you"], "Unread"), ("tasks", ["--needs-you"], "Tasks"),
                                    ("unread", ["demo", "--decisions"], "Unread")):
            calls = invoke(*args, command=command)
            self.assertEqual("Jeeves: " + name, calls["session.new_window"]["window_label"])
            self.assertEqual("", calls["session.new_window"]["layout"]["block"]["options"]["target"])
            self.assertEqual("", calls["session.new_window"]["layout"]["block"]["options"]["key"])
            self.assertNotIn("block.method", calls)

        # The same decision focuses its open tab. Another decision opens a new one.
        other = dict(block_id="other", creator_name=creator, flavor=creator+".board")
        state["sessions"]["s"]["windows"].append(dict(window_id="w2", layers=[dict(blocks=[other])]))
        needs_key = "unread|demo|demo-3qm.331||needs-you|"
        state["boards"] = dict(board=dict(summary=dict(view="work")),
                               other=dict(summary=dict(view="reports", target="Jeeves: demo · demo-3qm.331", key=needs_key),
                                          show=dict(view="reports")))
        calls = invoke("demo", "--needs-you", "--task", "demo-3qm.331", command="unread")
        self.assertNotIn("session.new_window", calls)
        self.assertEqual(dict(session_id="s", block_id="other", method="show", args=dict(
            view="reports", command="unread", project="demo", decisions=False, needs_you=True, commits=False,
            task="demo-3qm.331", entry="", target="Jeeves: demo · demo-3qm.331", key=needs_key)), calls["block.method"])
        self.assertEqual(dict(session_id="s", block_id="other"), calls["session.focus_block"])
        self.assertEqual("w2", calls["client.perform"]["args"]["window_id"])
        # The same title is not the same target: without --needs-you, or with decisions, it is another tab.
        for args in (["demo", "--task", "demo-3qm.33"], ["demo-int", "--task", "demo-3qm.331"], ["demo"],
                     ["demo", "--task", "demo-3qm.331"], ["demo", "--needs-you", "--decisions", "--task", "demo-3qm.331"]):
            calls = invoke(*args, command="unread")
            self.assertEqual("new-board", calls["session.focus_block"]["block_id"], args)
            # A filtered launch asks each board and sends no show. The unfiltered board asks nothing.
            self.assertEqual("summary" if len(args) > 1 else None, calls.get("block.method", {}).get("method"), args)
        # A board that is busy refuses the new selection. It still shows this exact target, so it gets the focus.
        del state["boards"]["other"]["show"]
        calls = invoke("demo", "--needs-you", "--task", "demo-3qm.331", command="unread")
        self.assertNotIn("session.new_window", calls)
        self.assertEqual("other", calls["session.focus_block"]["block_id"])
        self.assertEqual("summary", calls["block.method"]["method"])

        # An agent has no terminal on stdout. --open still opens the board and says so.
        def piped(*args, code=0, input=None):
            path.write_text(json.dumps(state))
            result = subprocess.run([BINARY, *args], capture_output=True, env=self.env, timeout=10, input=input)
            self.assertEqual(code, result.returncode, result.stderr)
            calls = {c[-2]: json.loads(c[-1]) for c in json.loads(path.read_text()).get("calls", []) if "api" in c}
            return result.stdout.decode(), result.stderr.decode(), calls
        out, _, calls = piped("tasks", "--json")
        self.assertNotIn("session.new_window", calls)
        out, _, calls = piped("tasks", "--task", "demo-pwfw.185", "--open")
        self.assertEqual("Opened Jeeves: Tasks · demo-pwfw.185\n", out)
        self.assertTrue(calls["session.new_window"]["focus"])
        self.assertIn("session.focus_block", calls)
        out, _, calls = piped("unread", "demo", "--needs-you", "--task", "demo-3qm.331", "--open")
        self.assertEqual("Focused Jeeves: demo · demo-3qm.331\n", out)
        out, _, calls = piped("unread", "demo", "--task", "demo-9zz.4", "--background")
        self.assertEqual("Opened Jeeves: demo · demo-9zz.4\n", out)
        self.assertFalse(calls["session.new_window"]["focus"])
        self.assertNotIn("session.focus_block", calls)
        self.assertNotIn("client.perform", calls)
        out, _, calls = piped("unread", "demo", "--needs-you", "--task", "demo-3qm.331", "--background")
        self.assertEqual(("Focused Jeeves: demo · demo-3qm.331\n", False), (out, "session.focus_block" in calls))
        out, _, calls = piped("projects", "--open")
        self.assertEqual("Opened Jeeves: Projects\n", out)
        # One entry: the same tab for the same ID, one tab for each ID, and no --decisions needed.
        for noted, kind in ((update, "progress"), (choice, "decision")):
            label = "Jeeves: demo · %s %s" % (kind, noted["entry_id"][:8])
            out, _, calls = piped("unread", "demo", "--entry", noted["entry_id"], "--open")
            self.assertEqual("Opened " + label + "\n", out)
            options = calls["session.new_window"]["layout"]["block"]["options"]
            self.assertEqual((noted["entry_id"], True, "demo", label), tuple(options[k] for k in ("entry", "decisions", "project", "target")))
        state["boards"]["other"] = dict(summary=dict(view="reports", target=label, key=options["key"]), show=dict(view="reports"))
        out, _, calls = piped("unread", "--entry", choice["entry_id"], "--open")
        self.assertEqual(("Focused " + label + "\n", False), (out, "session.new_window" in calls))
        self.assertEqual((choice["entry_id"], True, "demo"), tuple(calls["block.method"]["args"][k] for k in ("entry", "decisions", "project")))

        # Two entries whose IDs start with the same eight characters have the same title.
        # Each still gets its own tab, and a reply draft in one tab is never touched for the other.
        def entry_id(*parts):
            sha = hashlib.sha256()
            for part in parts:
                sha.update(struct.pack(">Q", len(part.encode())) + part.encode())
            return sha.hexdigest()
        seen, twins = {}, None
        for n in range(2_000_000):
            text = "- **T** twin note %d" % n
            ident = entry_id("twins", "progress", "unread", text, "0")
            if ident[:8] in seen:
                twins = [(seen[ident[:8]], entry_id("twins", "progress", "unread", seen[ident[:8]], "0")), (text, ident)]
                break
            seen[ident[:8]] = text
        del seen
        (first_text, first), (second_text, second) = twins
        self.assertEqual((first[:8], True), (second[:8], first != second))
        (self.home / "projects/twins").mkdir()
        (self.home / "projects/twins/progress.md").write_text("# Twins: progress\n## Unread\n\n%s\n\n%s\n\n## Log\n" % (first_text, second_text))
        self.assertEqual([first, second], [e["id"] for e in self.read_json("unread", "twins")["entries"]])
        twin_label = "Jeeves: twins · progress " + first[:8]
        def methods():
            return [(json.loads(c[-1])["block_id"], json.loads(c[-1])["method"])
                    for c in json.loads(path.read_text()).get("calls", []) if "api" in c and c[-2] == "block.method"]
        out, _, calls = piped("unread", "twins", "--entry", first, "--open")
        self.assertEqual("Opened " + twin_label + "\n", out)
        first_key = calls["session.new_window"]["layout"]["block"]["options"]["key"]
        self.assertIn(first, first_key)
        # The tab of the first entry holds a reply draft: it answers summary and refuses show.
        draft = dict(block_id="draft", creator_name=creator, flavor=creator+".board")
        state["sessions"]["s"]["windows"].append(dict(window_id="w3", layers=[dict(blocks=[draft])]))
        state["boards"]["draft"] = dict(summary=dict(view="reports", target=twin_label, key=first_key))
        out, _, calls = piped("unread", "twins", "--entry", second, "--open")
        self.assertEqual("Opened " + twin_label + "\n", out)
        options = calls["session.new_window"]["layout"]["block"]["options"]
        self.assertEqual((second, twin_label, True), (options["entry"], options["target"], second in options["key"]))
        self.assertNotEqual(first_key, options["key"])
        self.assertEqual("new-board", calls["session.focus_block"]["block_id"])
        self.assertEqual([("draft", "summary")], [m for m in methods() if m[0] == "draft"], "the draft tab got a show call for another entry")
        # The first entry again: the same tab, with its draft. The refused show is checked, not ignored.
        out, _, calls = piped("unread", "twins", "--entry", first, "--open")
        self.assertEqual(("Focused " + twin_label + "\n", False), (out, "session.new_window" in calls))
        self.assertEqual("draft", calls["session.focus_block"]["block_id"])
        self.assertEqual([("draft", "summary"), ("draft", "show"), ("draft", "summary")], [m for m in methods() if m[0] == "draft"])
        # Both tabs open: each entry focuses its own tab.
        twin = dict(block_id="twin", creator_name=creator, flavor=creator+".board")
        state["sessions"]["s"]["windows"].append(dict(window_id="w4", layers=[dict(blocks=[twin])]))
        state["boards"]["twin"] = dict(summary=dict(view="reports", target=twin_label, key=options["key"]), show=dict(view="reports"))
        for ident, block in ((second, "twin"), (first, "draft"), (second, "twin")):
            out, _, calls = piped("unread", "twins", "--entry", ident, "--open")
            self.assertEqual(("Focused " + twin_label + "\n", block, False),
                             (out, calls["session.focus_block"]["block_id"], "session.new_window" in calls))
            self.assertEqual(ident, calls["block.method"]["args"]["entry"] if block == "twin" else first)
        # A board that refuses show and then shows another target is not this target. Jeeves opens a new tab.
        state["boards"]["draft"] = dict(summary=[dict(key=first_key), dict(key="unread|twins|||needs-you|")])
        out, _, calls = piped("unread", "twins", "--entry", first, "--open")
        self.assertEqual(("Opened " + twin_label + "\n", first), (out, calls["session.new_window"]["layout"]["block"]["options"]["entry"]))
        self.assertEqual("new-board", calls["session.focus_block"]["block_id"])
        # The same when the board stops answering after the refusal.
        state["boards"]["draft"] = dict(summary=[dict(key=first_key)])
        out, _, calls = piped("unread", "twins", "--entry", first, "--open")
        self.assertEqual("Opened " + twin_label + "\n", out)
        self.assertEqual([("draft", "summary"), ("draft", "show"), ("draft", "summary")], [m for m in methods() if m[0] == "draft"])
        state["boards"]["draft"] = dict(summary=dict(view="reports", target=twin_label, key=first_key))
        out, _, calls = piped("unread", "demo", "--entry", update["entry_id"], "--background")
        self.assertEqual(("Opened Jeeves: demo · progress %s\n" % update["entry_id"][:8], False),
                         (out, calls["session.new_window"]["focus"]))
        out, err, calls = piped("unread", "demo", "--entry", entry, "--open", code=1)
        self.assertEqual(("", True, {}), (out, "No unread entry has this ID" in err, calls))
        # note --open writes the entry and opens its tab in one command.
        out, _, calls = piped("note", "demo", "--open", input=b"Tests pass on the branch.")
        added, ident, opened = out.splitlines()
        self.assertEqual("Added to projects/demo/progress.md", added)
        fresh = ident.removeprefix("Entry ID: ")
        self.assertRegex(fresh, "^[0-9a-f]{64}$")
        self.assertEqual("Opened Jeeves: demo · progress " + fresh[:8], opened)
        self.assertEqual(fresh, calls["session.new_window"]["layout"]["block"]["options"]["entry"])
        self.assertTrue(calls["session.new_window"]["focus"])
        self.assertEqual([fresh], [e["id"] for e in self.read_json("unread", "--entry", fresh)["entries"]])
        out, _, calls = piped("note", "demo", "--decision", "--background", input=b"NEEDS YOU: pick a name.")
        named = out.splitlines()[1].removeprefix("Entry ID: ")
        self.assertEqual("Opened Jeeves: demo · decision " + named[:8], out.splitlines()[2])
        self.assertFalse(calls["session.new_window"]["focus"])
        self.assertNotIn("session.focus_block", calls)
        for args in (("note", "demo", "--open", "--json"), ("note", "demo", "--background", "--json")):
            self.assertEqual({}, piped(*args, code=2, input=b"x")[2], args)
        state["creators"] = []
        # A board that cannot open does not undo the note. The error says so and gives the command.
        before = (self.home / "projects/demo/progress.md").read_text()
        out, err, calls = piped("note", "demo", "--open", input=b"Saved without a board.", code=1)
        saved = out.splitlines()[1].removeprefix("Entry ID: ")
        self.assertEqual("Added to projects/demo/progress.md", out.splitlines()[0])
        self.assertIn("the entry is saved", err)
        self.assertIn("jeeves unread demo --entry %s --open" % saved, err)
        after = (self.home / "projects/demo/progress.md").read_text()
        self.assertEqual((1, 0), (after.count("Saved without a board."), before.count("Saved without a board.")))
        out, err, calls = piped("tasks", "--task", "demo-pwfw.185", "--open", code=1)
        self.assertEqual(("", True), (out, "jeeves doctor" in err))
        self.env.pop("REX_BLOCK")
        out, err, calls = piped("tasks", "--open", code=1)
        self.assertEqual(("", True, {}), (out, "REX_BLOCK" in err, calls))
        for args in (("tasks", "--open", "--json"), ("unread", "--background", "--plain"), ("tasks", "--task", "a b"),
                     ("tasks", "--task", "-x"), ("tasks", "--task"), ("unread", "--entry", "abc"), ("tasks", "--entry", entry),
                     ("tasks", "--project", "Bad_Name"), ("projects", "--entry", entry), ("housekeeping", "--task", "a")):
            self.assertEqual({}, piped(*args, code=2)[2], args)

    def test_local_changes_inspection_only(self):
        (self.root/"src").mkdir()
        (self.home/".git").mkdir()
        (self.home/".beads").mkdir()
        (self.home/".beads/issues.jsonl").write_text("")
        git = self.root/"tools/git"
        git.write_text(f"""#!{sys.executable}
import sys
from pathlib import Path
if "rev-parse" in sys.argv: print('a'*40)
elif "log" in sys.argv: print('a'*40+'\\t\\t2026-01-01\\tchange\\tmain')
elif sys.argv[-1]=='push': Path('sent').touch()
""")
        git.chmod(0o700)
        self.config.update(repositories=dict(root=str(self.root/"src")), tools=dict(git=str(git)))
        self.save_config()
        repo, = self.read_json("local-changes")["repositories"]
        self.assertEqual("change", repo["commits"][0]["description"])
        self.assertEqual(1, repo["ahead_count"])
        self.assertIn("change", self.read_json("local-changes", "diff", repo["path"])["summary"])
        args = ("local-changes", "push", str(self.home))
        self.run_cli(*args, "--if-head", "a"*40, "--yes", code=2)
        self.assertFalse((self.home/"sent").exists())

    def test_local_changes_scans_repositories_together(self):
        tree = self.root/"src"
        names = ["a", "b", "bad", "c", "d", "e"]
        for name in names: (tree/"org"/name/".git").mkdir(parents=True)
        (self.home/".git").mkdir()
        (self.home/".beads").mkdir()
        (self.home/".beads/issues.jsonl").write_text("".join(json.dumps(dict(
            id="demo-"+name, status="open", description=f"Project: {tree}/org/{name}"))+"\n" for name in names))
        marks = self.root/"marks"
        marks.mkdir()
        git = self.root/"tools/git"
        # Each log waits for a second log. A serial scan never satisfies it.
        git.write_text(f"""#!{sys.executable}
import os, sys, time
from pathlib import Path
repo = Path(sys.argv[sys.argv.index("-C")+1]).name
if "remote" in sys.argv: print("origin")
elif "log" in sys.argv:
    if repo == "bad": sys.exit("synthetic failure in bad")
    marks = Path({str(marks)!r})
    (marks/repo).touch()
    deadline = time.time()+10
    while os.environ.get("WAIT_FOR_PEER") and len(list(marks.iterdir())) < 2:
        if time.time() > deadline: sys.exit("no concurrent scan")
        time.sleep(0.01)
    print('a'*40+'\\t\\t2026-01-01\\tchange in '+repo+'\\tmain')
""")
        git.chmod(0o700)
        self.config.update(repositories=dict(root=str(tree)), tools=dict(git=str(git)))
        self.save_config()
        self.env["WAIT_FOR_PEER"] = "1"
        first = self.read_json("local-changes")["repositories"]
        self.assertEqual(sorted(r["path"] for r in first), [r["path"] for r in first])
        self.assertEqual(len(names)+1, len(first))
        for row in first:
            name = Path(row["path"]).name
            if name == "bad":
                self.assertIn("synthetic failure in bad", row["error"])
                self.assertEqual([], row["commits"])
            else:
                self.assertEqual("", row["error"], row)
                self.assertEqual(["change in "+name], [c["subject"] for c in row["commits"]])
        self.assertEqual(first, self.read_json("local-changes")["repositories"])

    def test_terminal_cleanup_rechecks_target(self):
        self.housekeeping_fixture()
        path = Path(self.env["JEEVES_TEST_REX"])
        win = dict(window_id="w", label="", layers=[dict(blocks=[dict(block_id="b")])])
        state = dict(sessions=dict(s=dict(label="demo", windows=[win])),
                     processes=dict(b=dict(foreground=dict(pid=os.getpid(), argv0="fish", cwd=str(self.root)))))
        path.write_text(json.dumps(state))
        tab_item = next(x for x in self.read_json("housekeeping")["items"] if x["kind"] == "tab")
        self.assertEqual((self.root.name, ""), (tab_item["summary"], tab_item["reason"]))
        # Terminal actions must not run repository inventory between board refreshes.
        scanned = self.root / "scanned"
        self.env["JJ_SCAN_MARKER"] = str(scanned)
        args = ("housekeeping", "act", "--kind")
        self.run_cli(*args, "kill-session", "--target", "s", "--yes", code=1)
        self.run_cli(*args, "close-tab", "--target", "w", "--yes",
                     env=dict(self.env, REX_SESSION="s", REX_BLOCK="b"), code=1)
        state["sessions"]["s"]["active_window_id"] = "w"
        path.write_text(json.dumps(state))
        self.run_cli(*args, "close-tab", "--target", "w", "--yes", code=1)
        state["sessions"]["s"].pop("active_window_id")
        path.write_text(json.dumps(state))
        self.run_cli(*args, "close-tab", "--target", "w", "--yes")
        state = json.loads(path.read_text())
        self.assertFalse(state["sessions"]["s"]["windows"])
        self.assertFalse(scanned.exists())
        session_item = next(x for x in self.read_json("housekeeping")["items"] if x["kind"] == "session")
        self.assertEqual((["kill-session"], ""), (session_item["safe_actions"], session_item["reason"]))
        scanned.unlink()  # The full refresh did inspect repositories.
        path.write_text(json.dumps(dict(state, detached=[dict(block_id="other")])))
        self.run_cli(*args, "kill-session", "--target", "s", "--yes", code=1)
        path.write_text(json.dumps(state))
        self.run_cli(*args, "kill-session", "--target", "s", "--yes")
        self.assertFalse(json.loads(path.read_text())["sessions"])
        self.assertFalse(scanned.exists())

    @unittest.skipUnless(shutil.which("jj") and shutil.which("git"), "requires jj and git")
    def test_housekeeping_trash(self):
        old = self.housekeeping_fixture()
        repo = old.parent / "project.root"
        old.joinpath(".jj").rmdir()
        old.rmdir()
        repo.joinpath(".jj").rmdir()
        self.config["tools"].update(jj=shutil.which("jj"), git=shutil.which("git"))
        self.save_config()

        def jj(*args, cwd=repo):
            return subprocess.check_output([self.config["tools"]["jj"], *args], cwd=cwd,
                                           env=self.env, stderr=subprocess.PIPE)
        jj("git", "init")
        (repo/"file").write_text("base")
        jj("commit", "-m", "base")
        jj("bookmark", "create", "main", "-r", "@-")
        def add(name):
            path = repo.with_name("project." + name)
            jj("workspace", "add", "--name", name, str(path), "-r", "main")
            return path
        path = add("work")
        forgotten = add("old")
        jj("workspace", "forget", "old")
        link = add("dirty")
        (link/"file").write_text("changed")
        pending = add("pending")
        (pending/"file").write_text("unique")
        jj("commit", "-m", "pending", cwd=pending)
        jj("bookmark", "create", "topic", "-r", "@-", cwd=pending)
        alias = repo.with_name("project.alias")
        alias.symlink_to(forgotten)
        outside = self.root/"project.outside"
        outside.mkdir()
        unrelated = repo.with_name("project.data")
        unrelated.mkdir()
        (unrelated/"important").touch()

        def rows():
            report = json.loads(self.run_cli("housekeeping", "--json"))
            self.assertFalse(report["errors"], report["errors"])
            return {Path(x["path"]): x for x in report["items"]}

        args = ("housekeeping", "act", "--kind", "trash-workspace", "--target")
        self.run_cli(*args, str(path), code=2)
        self.assertEqual("open Bead", rows()[path]["reason"])
        (self.home/".beads/issues.jsonl").write_text("")
        items = rows()
        self.assertEqual({path:"landed", forgotten:"forgotten", link:"dirty", pending:"unlanded"},
                         {k:v["status"] for k,v in items.items()})
        self.assertEqual([path, forgotten], sorted([p for p in items if items[p]["safe_actions"]], reverse=True))
        for target in (repo, alias, outside, unrelated, link, pending):
            self.run_cli(*args, str(target), "--yes", code=1)
            self.assertTrue(target.exists())
        (forgotten/"file").write_text("unsaved")
        self.assertEqual("dirty", rows()[forgotten]["status"])
        self.run_cli(*args, str(forgotten), "--yes", code=1)
        (forgotten/"file").write_text("base")
        shutil.rmtree(self.state)
        self.assertEqual("forgotten", rows()[forgotten]["status"])
        self.assertFalse(self.state.exists())
        colored_hk = self.run_cli("--color=always", "housekeeping", "--plain")
        self.assertIn(b"\x1b[33mdirty\x1b[0m", colored_hk)
        self.assertIn(b"\x1b[33munlanded\x1b[0m", colored_hk)
        self.state.mkdir()
        self.claim("owner", "s", os.getpid())
        receipt = self.state/"workers/runs/owner.json"
        receipt.write_text(json.dumps(dict(json.loads(receipt.read_text()), cwd=str(path/"child"))))
        self.assertEqual("active", rows()[path]["status"])
        self.run_cli(*args, str(path), "--yes", code=1)
        receipt.unlink()
        self.run_cli(*args, str(path), "--yes", "--expect", "forgotten", code=1)
        self.assertIn(b"work:", jj("workspace", "list"))
        trash = self.root/".Trash"
        trash.mkdir(exist_ok=True)
        (trash/forgotten.name).mkdir()
        for target, forget in ((forgotten, False), (path, True)):
            result = json.loads(self.run_cli(*args, str(target), "--yes", "--expect",
                                             items[target]["status"], "--json"))
            self.assertEqual((1, str(target), forget), (result["schema"], result["target"], result["forgot"]))
            dest = Path(result["destination"])
            self.assertEqual(trash, dest.parent)
            self.assertEqual("base", (dest/"file").read_text())
            self.assertFalse(target.exists())
            self.assertNotIn(target, rows())
        self.assertNotIn(b"work:", jj("workspace", "list"))
        self.assertFalse(list((trash/forgotten.name).iterdir()))
        missing = add("gone")
        moved = self.root / "saved-checkout"
        missing.rename(moved)
        forget_args = ("housekeeping", "act", "--kind", "forget-workspace", "--target")
        self.assertEqual(["forget-workspace"], rows()[missing]["safe_actions"])
        missing.symlink_to(self.root / "absent")
        self.run_cli(*forget_args, str(missing), "--yes", code=1)
        missing.unlink()
        self.run_cli(*forget_args, str(repo), "--yes", code=1)
        receipt = json.loads(self.run_cli(*forget_args, str(missing), "--yes", "--json"))
        self.assertEqual((True, ""), (receipt["forgot"], receipt["destination"]))
        self.assertNotIn(b"gone:", jj("workspace", "list"))
        self.assertIn(b"default:", jj("workspace", "list"))
        self.assertTrue(moved.is_dir())
        empty = repo.with_name("project.empty")
        empty.mkdir()
        self.assertIn(str(trash/empty.name).encode(), self.run_cli(*args, str(empty), "--yes"))

    def housekeeping_fixture(self):
        tree = self.root / "src"
        repo = tree / "org/project/project.root"
        workspace = repo.parent / "project.work"
        (repo / ".jj").mkdir(parents=True)
        workspace.mkdir()
        (workspace / ".jj").mkdir()
        jj = self.root / "tools/jj"
        jj.write_text(f'#!{sys.executable}\nimport json, os, sys\na = sys.argv\n'
                      'if "JJ_SCAN_MARKER" in os.environ: open(os.environ["JJ_SCAN_MARKER"], "w").close()\n'
                      f'if "workspace" in a: print("default\\t{repo}\\nwork\\t{workspace}")\n'
                      'elif "status" in a: print("The working copy has no changes")\n'
                      'elif "log" in a: print("qxukvztullkl ")\n'
                      'elif "file" in a: pass\n'
                      'else: raise AssertionError(a)\n')
        jj.chmod(0o700)
        rex_state = self.root / "rex-state.json"
        rex_state.write_text('{"sessions": {}}')
        self.env["JEEVES_TEST_REX"] = str(rex_state)
        self.config.update(repositories={"root": str(tree)}, terminal={"backend": "rex"},
                           tools={"jj": str(jj), "rex": str(ROOT / "scripts/fixtures/rex.py")})
        self.save_config()
        (self.home / ".beads").mkdir()
        (self.home / ".beads/issues.jsonl").write_text(json.dumps(issue("plain", status="open", description=str(workspace))) + "\n")
        return workspace

    def test_housekeeping_probes_workspaces_together_and_snapshots_in_turn(self):
        shutil.rmtree(self.housekeeping_fixture())
        tree = self.root / "src"
        layout = dict(other=["o0", "o1"], project=["w0", "w1", "w2", "w3", "w4", "w5"])
        for name, leaves in layout.items():
            (tree / "org" / name / f"{name}.root/.jj").mkdir(parents=True, exist_ok=True)
            for leaf in leaves: (tree / "org" / name / f"{name}.{leaf}/.jj").mkdir(parents=True)
        marks = self.root / "marks"
        marks.mkdir()
        jj = self.root / "tools/jj"
        # status fails if another status runs in the same repository.
        # Each log waits for a second log. A serial probe never satisfies it.
        jj.write_text(f"""#!{sys.executable}
import json, os, sys, time
from pathlib import Path
a = sys.argv
at = Path(a[a.index("-R")+1])
name = at.parent.name
if "workspace" in a:
    print(f"default\\t{{at}}")
    for leaf in json.loads({json.dumps(json.dumps(layout))})[name]: print(f"{{leaf}}\\t{{at.parent}}/{{name}}.{{leaf}}")
elif "status" in a:
    try: os.close(os.open(at.parent/"snapshot.lock", os.O_CREAT | os.O_EXCL))
    except FileExistsError: sys.exit("two snapshots in one repository")
    time.sleep(0.05)
    os.unlink(at.parent/"snapshot.lock")
    print("The working copy has no changes")
elif "log" in a:
    marks = Path({str(marks)!r})
    (marks/at.name).touch()
    deadline = time.time()+10
    while len(list(marks.iterdir())) < 2:
        if time.time() > deadline: sys.exit("no concurrent probe")
        time.sleep(0.01)
    print("abc change in "+at.name)
elif "file" in a: pass
else: raise AssertionError(a)
""")
        result = self.read_json("housekeeping")
        self.assertEqual([], result["errors"])
        expected = [f"{name}.{leaf}" for name, leaves in layout.items() for leaf in leaves]
        self.assertEqual(expected, [Path(w["path"]).name for w in result["workspaces"]])
        for w in result["workspaces"]:
            self.assertEqual((True, ["abc change in "+Path(w["path"]).name], False), (w["clean"], w["unlanded_commits"], w["in_use_by_tab"]), w)
        self.assertEqual("in_use_by_tab", list(result["workspaces"][0])[-1])

    def test_housekeeping_probes_a_repository_while_other_listings_wait(self):
        shutil.rmtree(self.housekeeping_fixture())
        tree = self.root / "src"
        for name in ("early", "late"):
            (tree / "org" / name / f"{name}.root/.jj").mkdir(parents=True, exist_ok=True)
        (tree / "org/early/early.work/.jj").mkdir(parents=True)
        mark = self.root / "probed"
        jj = self.root / "tools/jj"
        # The late listing waits for the probe of the early repository.
        # A probe that starts after every listing never satisfies it.
        jj.write_text(f"""#!{sys.executable}
import sys, time
from pathlib import Path
a = sys.argv
at = Path(a[a.index("-R")+1])
mark = Path({str(mark)!r})
if "workspace" in a:
    print(f"default\\t{{at}}")
    if at.parent.name == "early": print(f"work\\t{{at.parent}}/early.work")
    elif at.parent.name == "late":
        deadline = time.time()+10
        while not mark.exists():
            if time.time() > deadline: sys.exit("no probe during the listing")
            time.sleep(0.01)
elif "status" in a: print("The working copy has no changes")
elif "log" in a:
    mark.touch()
    print("abc change")
else: raise AssertionError(a)
""")
        result = self.read_json("housekeeping")
        self.assertEqual([], result["errors"])
        self.assertEqual(["early.work"], [Path(w["path"]).name for w in result["workspaces"]])

    def test_housekeeping_reads_commits_and_files_in_one_jj_call(self):
        workspace = self.housekeeping_fixture()
        for name in ("src", "node_modules", "stray"): (workspace / name).mkdir()
        (workspace / "README.md").touch()
        jj = self.root / "tools/jj"
        repo = workspace.parent / "project.root"
        head = (f'#!{sys.executable}\nimport sys\na = sys.argv\n'
                f'if "workspace" in a: print("default\\t{repo}\\nwork\\t{workspace}")\n'
                'elif "status" in a: print("The working copy has no changes")\n')
        expected = (["abc first", "def second"], dict(cache=["node_modules"], other=["stray"]))
        def row():
            result = self.read_json("housekeeping")
            self.assertEqual([], result["errors"])
            w, = result["workspaces"]
            self.assertNotIn("extras_error", w)
            return w["unlanded_commits"], w["extras"]
        # A file line starts with a tab. Any other read fails this fake.
        jj.write_text(head + 'elif "log" in a and "self.files()" in a[-1]: print("\\tREADME.md\\n\\tsrc/a b\\nabc first\\ndef second")\n'
                             'else: raise AssertionError(a)\n')
        self.assertEqual(expected, row())
        # A jj without the joint read still answers the two plain reads.
        jj.write_text(head + 'elif "log" in a and "self.files()" in a[-1]: sys.exit("no files method")\n'
                             'elif "log" in a: print("abc first\\ndef second")\n'
                             'elif "file" in a: print("README.md\\nsrc/a b")\n'
                             'else: raise AssertionError(a)\n')
        self.assertEqual(expected, row())

    def test_housekeeping_asks_jj_for_a_workspace_list_once_for_each_operation(self):
        workspace = self.housekeeping_fixture()
        repo = workspace.parent / "project.root"
        heads = repo / ".jj/repo/op_heads/heads"
        heads.mkdir(parents=True)
        store = repo / ".jj/repo/workspace_store/index"
        store.parent.mkdir()
        store.write_text("one")
        (heads / ("a" * 128)).touch()
        jj = self.root / "tools/jj"
        asked = self.root / "asked"
        jj.write_text(jj.read_text().replace('if "workspace" in a:', f'if "workspace" in a:\n    open({str(asked)!r}, "a").write(".")\nif "workspace" in a:'))
        def load():
            result = self.read_json("housekeeping")
            self.assertEqual([], result["errors"])
            self.assertEqual([str(workspace)], [w["path"] for w in result["workspaces"]])
            return len(asked.read_text())
        self.assertEqual((1, 1), (load(), load()))
        memo = self.state / "housekeeping-workspace-lists.json"
        self.assertIn("a" * 128, memo.read_text())
        # A new operation, or a new state of the path store, asks jj again.
        (heads / ("a" * 128)).rename(heads / ("b" * 128))
        self.assertEqual((2, 2), (load(), load()))
        self.assertNotIn("a" * 128, memo.read_text())
        store.write_text("three")
        self.assertEqual((3, 3), (load(), load()))
        # Two current operations, or a damaged file, are no key: jj answers each load.
        (heads / ("c" * 128)).touch()
        self.assertEqual((4, 5), (load(), load()))
        (heads / ("c" * 128)).unlink()
        memo.write_text("{")
        self.assertEqual((6, 6), (load(), load()))
        # An action never trusts the memo.
        self.run_cli("housekeeping", "act", "--kind", "trash-workspace", "--target", str(workspace), "--yes", code=1)
        self.assertEqual(7, len(asked.read_text()))

    def test_housekeeping_probes_panes_together(self):
        self.housekeeping_fixture()
        marks = self.root / "marks"
        marks.mkdir()
        rex = Path(self.env["JEEVES_TEST_REX"])
        windows = [dict(window_id=f"w{n}", label=f"tab {n}", layers=[dict(blocks=[dict(block_id=f"b{n}")])]) for n in range(4)]
        process = dict(foreground=dict(pid=os.getpid(), argv0="fish", cwd=str(self.root)))
        rex.write_text(json.dumps(dict(sessions=dict(s=dict(label="demo", windows=windows)), process_marks=str(marks),
                                       processes={f"b{n}": process for n in range(4)})))
        result = self.read_json("housekeeping")
        self.assertEqual([], result["errors"])
        self.assertEqual([f"b{n}" for n in range(4)], [w["blocks"][0]["block_id"] for w in result["tabs"][0]["windows"]])
        self.assertEqual({str(self.root)}, {w["blocks"][0]["cwd"] for w in result["tabs"][0]["windows"]})

    def test_housekeeping_preserves_empty_commit_description_space(self):
        self.housekeeping_fixture()
        result = json.loads(self.run_cli("housekeeping", "--json"))
        self.assertEqual(["qxukvztullkl "], result["workspaces"][0]["unlanded_commits"])

    def test_housekeeping_absent_labels_are_null(self):
        self.housekeeping_fixture()
        result = json.loads(self.run_cli("housekeeping", "--json"))
        self.assertIsNone(result["workspaces"][0]["open_beads"][0]["labels"])
        ledger = self.home / ".beads/issues.jsonl"
        row = json.loads(ledger.read_text())
        row["labels"] = []
        ledger.write_text(json.dumps(row) + "\n")
        self.assertEqual([], json.loads(self.run_cli("housekeeping", "--json"))["workspaces"][0]["open_beads"][0]["labels"])

    def test_json_outputs_have_expected_fields(self):
        self.config["operator"] = {"name": "Fixture"}
        self.save_config()
        result = json.loads(self.run_cli("intake", "--title", "Later", "--brief", "Outcome: save only."))
        self.assertEqual({"id", "drop", "note", "project"}, set(result))
        # init must remain offline: these local tools satisfy only its real
        # prerequisite/history/ledger calls, never an installer or login hook.
        tool = self.root / "tools/offline-init"
        tool.write_text(f'#!{sys.executable}\nimport sys\nif sys.argv[1:3] == ["config", "get"]: raise SystemExit(1)\n')
        tool.chmod(0o700)
        for name in ("jj", "git", "br", "gh"):
            shutil.copyfile(tool, self.root / "tools" / name)
            (self.root / "tools" / name).chmod(0o700)
        env = dict(self.env, PATH=str(self.root / "tools"), JEEVES_HOME="")
        home = self.root / "initialized-0"
        self.run_cli("init", "--source-root", str(self.root / "src"), str(home), env=env)
        config = json.loads((home / "config/jeeves.json").read_text())
        self.assertEqual({"identity", "log_dir", "operator", "repositories", "state_dir"}, set(config))
        self.assertEqual({"name", "actor", "session_id"}, set(config["identity"]))
        self.housekeeping_fixture()
        report = json.loads(self.run_cli("housekeeping", "--json"))
        self.assertEqual({"tabs", "workspaces", "errors", "items", "status", "schema"}, set(report))
        row = report["workspaces"][0]
        self.assertTrue({"repo", "name", "path", "exists", "clean", "open_beads"}.issubset(set(row)))
        self.assertEqual({"id", "status", "labels", "assignee", "title"}, set(row["open_beads"][0]))
        status = json.loads(self.run_cli("status", "--json"))
        self.assertEqual({"status", "heartbeat", "manager", "note", "recorded_manager", "terminal", "terminal_reason"}, set(status))

    def test_spring_clean_populates_and_redacts_every_section(self):
        tree = self.root / "repositories"
        tree.mkdir()
        self.config["repositories"] = {"root": str(tree)}
        self.save_config()
        env = dict(self.env, PATH="/nonexistent")

        empty = json.loads(self.run_cli("spring-clean", "--section", "skills", env=env))
        self.assertEqual({"generated", "since", "sections", "summaries", "errors"}, set(empty))
        secret = "ghp_" + "Ab7Q" * 6
        fixtures = {
            ".agents/skills/demo/SKILL.md": "# Synthetic skill\n",
            ".claude.json": json.dumps({"mcpServers": {"demo": {"command": "/synthetic/missing-tool"}}}),
            ".pi/agent/sessions/demo.jsonl": json.dumps({"timestamp": "2026-11-15T00:00:00Z", "message": {"role": "user", "content": "synthetic " + secret}}) + "\n",
            "Library/LaunchAgents/demo.plist": f"<plist><dict><key>Label</key><string>synthetic.demo</string><key>Program</key><string>{self.root}/missing-program</string></dict></plist>",
            ".npm/cache/demo": "synthetic cache",
        }
        for relative, body in fixtures.items():
            path = self.root / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(body)
        for section in ("skills", "mcp_servers", "credentials", "processes", "other", None):
            with self.subTest(section=section):
                args = ("--section", section) if section else ()
                raw = self.run_cli("spring-clean", *args, env=env)
                self.assertNotIn(secret.encode(), raw)
                report = json.loads(raw)
                expected = (section,) if section else ("skills", "mcp_servers", "credentials", "processes", "other")
                for name in expected:
                    self.assertTrue(report["sections"][name], f"fixture did not exercise {name} item records")

    def claim(self, name, session, pid):
        started = subprocess.check_output(["/bin/ps", "-p", str(pid), "-o", "lstart="], text=True).strip()
        path = self.state / "workers/runs" / (name + ".json")
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(dict(name=name, task_id="task", cwd=str(self.root), phase="launched",
            agent_session_id=session, generation=1, claimed_at=time.time(),
            claim=dict(pid=pid, started=started, session_id="group", block_id="pane"))))
        return dict(self.env, JEEVES_WORKER_NAME=name, JEEVES_WORKER_SESSION_ID=session, JEEVES_WORKER_PID=str(pid))

    def test_intercom_mailboxes(self):
        self.config.update(identity=dict(name="manager", session_id="main"))
        self.save_config()
        deputy = dict(self.env, JEEVES_DEPUTY="alpha")
        directory = self.state / "deputies/alpha"
        directory.mkdir(parents=True)
        (directory / "manager.json").write_text("{}")
        a = self.claim("worker-a", "first", os.getpid())
        b = self.claim("worker-b", "second", os.getpid())

        def command(env, *args, **kw):
            row = json.loads(self.run_cli("intercom", *args, env=env, **kw))
            self.assertGreater(row["command_started_at"], 0)
            self.assertGreaterEqual(row["command_finished_at"], row["command_started_at"])
            if row.get("ok"):
                self.assertGreaterEqual(row["elapsed_ms"], row["dispatch_elapsed_ms"])
                self.assertGreaterEqual(row["dispatch_finished_at"], row["dispatch_started_at"])
            return row

        def receive(env):
            event = json.loads(self.run_cli("events", "--wait", env=env))
            self.assertGreaterEqual(event["age_ms"], 0)
            return event

        roster = command(self.env, "list", "--json")["sessions"]
        self.assertEqual(["deputy", "manager", "worker", "worker"], sorted(p["kind"] for p in roster))
        self.assertEqual(["manager"], [p["name"] for p in roster if p["self"]])
        request = command(deputy, "ask", "--to", "worker-a", "--text", "status?")
        self.assertEqual("stored, recipient live", request["delivery"])
        msg = receive(a)
        self.assertEqual((request["id"], True, "manager-alpha", "main-deputy-alpha"),
                         (msg["id"], msg["expects_reply"], msg["from"], msg["from_id"]))
        reply = ["intercom", "reply", "--id", request["id"], "--text", "ready", "--json"]
        self.run_cli(*reply, env=b, code=1)
        with ThreadPoolExecutor(2) as pool:
            results = list(pool.map(lambda _: subprocess.run([BINARY, *reply], env=a, capture_output=True, timeout=5), range(2)))
        self.assertEqual([0, 1], sorted(p.returncode for p in results))
        self.assertEqual(request["id"], receive(deputy)["reply_to"])
        self.assertEqual("runtime_error", json.loads(self.run_cli(*reply, env=a, code=1))["status"])
        command(a, "send", "--to", "worker-b", "--no-wake", "--text", "-", input=b"worker message\n")
        self.assertTrue(receive(b)["no_wake"])
        self.assertEqual("stored", command(b, "send", "--to", "main", "--text", "done")["delivery"])
        for head in ("r2", "r3"):
            packet = "review atlas task r1.." + head + " docs=b1"
            command(deputy, "send", "--to", "worker-b", "--text", packet)
            self.assertEqual(packet, receive(b)["text"])
            command(b, "send", "--to", "manager-alpha", "--text", packet + " clear")
            self.assertEqual(packet + " clear", receive(deputy)["text"])
        self.assertEqual("done", receive(self.env)["text"])
        self.assertEqual(b"", self.run_cli("events"))
        expired = command(a, "ask", "--to", "main", "--text", "old")
        inbox = self.state / "intercom/inbox.jsonl"
        rows = [json.loads(line) for line in inbox.read_text().splitlines()]
        rows[-1]["enqueued_at"] -= 601
        inbox.write_text("".join(json.dumps(row) + "\n" for row in rows))
        self.run_cli("intercom", "reply", "--id", expired["id"], "--text", "late", code=1)

    def test_watchdog_mailbox_and_stale_worker_claim(self):
        self.config.update(identity=dict(name="manager", session_id="main"))
        self.save_config()
        (self.state / "watchdog.json").write_text(json.dumps(dict(agent_session_id="watchdog-run")))
        dog = dict(self.env, JEEVES_WORKER_NAME="Jeeves watchdog", JEEVES_WORKER_SESSION_ID="watchdog-run",
                   JEEVES_WORKER_PID=str(os.getpid()))
        self.run_cli("worker", "attach", env=dog)
        self.run_cli("intercom", "send", "--to", "Jeeves watchdog", "--text", "check")
        self.assertEqual("check", json.loads(self.run_cli("events", env=dog))["text"])
        alert = ("intercom", "send", "--to", "main", "--text", "watchdog alpha rev stall-or-drift")
        for _ in range(3):
            self.run_cli(*alert, env=dog)
        self.run_cli(*alert, env=dog, code=1)
        stale = self.claim("review", "first", os.getpid())
        path = self.state / "workers/runs/review.json"
        record = json.loads(path.read_text())
        record["claim"]["started"] = "different process"
        path.write_text(json.dumps(record))
        self.run_cli("intercom", "send", "--to", "main", "--text", "stale", env=stale, code=1)
        receipt = json.loads(self.run_cli("intercom", "send", "--to", "review", "--text", "queued"))
        self.assertEqual("stored", receipt["delivery"])

    def test_concurrent_intercom_writers(self):
        self.config.update(identity=dict(name="manager", session_id="main"))
        self.save_config()
        def send(n):
            text = str(n) + "\n" + "x" * 20000
            receipt = json.loads(self.run_cli("intercom", "send", "--to", "main", "--text", text))
            return receipt["id"], text
        with ThreadPoolExecutor(12) as pool:
            sent = list(pool.map(send, range(48)))
        records = [json.loads(line) for line in self.run_cli("events").splitlines()]
        self.assertCountEqual(sent, [(row["id"], row["text"]) for row in records])

    def test_intercom_seals_a_crash_tail(self):
        self.config.update(identity=dict(name="manager", session_id="main"))
        self.save_config()
        worker = self.claim("worker-a", "first", os.getpid())
        inbox = self.state / "intercom/inbox.jsonl"
        inbox.parent.mkdir()
        prior = json.dumps(dict(v=1, event="message", id="prior", text="kept")).encode() + b"\n"
        torn = b'{"v":1,"event":"message","id":"torn-ask","from_id":"first","expects_reply":true,"text":"hal'
        inbox.write_bytes(prior + torn)

        def send(*args, env=None):
            return json.loads(self.run_cli("intercom", *args, env=env or worker))

        # A reader does not consume the open tail. A reply cannot find its ask.
        self.assertEqual(prior, self.run_cli("events"))
        self.run_cli("intercom", "reply", "--id", "torn-ask", "--text", "no", code=1)
        self.assertEqual(prior + torn, inbox.read_bytes())

        first = send("send", "--to", "main", "--text", "fresh")
        self.assertEqual("stored", first["delivery"])
        data = inbox.read_bytes()
        self.assertTrue(data.startswith(prior + torn + b"\n"))
        appended = data[len(prior) + len(torn) + 1:]
        self.assertEqual((1, first["id"], "fresh"), (appended.count(b"\n"), json.loads(appended)["id"], json.loads(appended)["text"]))
        lines = self.run_cli("events").splitlines(keepends=True)
        self.assertEqual(appended, lines[1])
        notice = json.loads(lines[0])
        self.assertEqual(("intercom-corrupt-record", str(inbox), len(prior), len(torn) + 1),
                         tuple(notice[k] for k in ("event", "inbox", "offset", "bytes")))
        self.assertEqual(torn + b"\n", data[notice["offset"]:notice["offset"] + notice["bytes"]])
        self.assertEqual(b"", self.run_cli("events"))
        failed = json.loads(self.run_cli("intercom", "reply", "--id", "torn-ask", "--text", "no", "--json", code=1))
        self.assertEqual("unknown inbound ask", failed["message"])

        # A torn reply in the asker's inbox does not answer the ask and does not hide the real reply.
        ask = send("ask", "--to", "main", "--text", "status?")
        target = json.loads(self.run_cli("intercom", "send", "--to", "worker-a", "--text", "hello"))
        self.assertEqual("stored, recipient live", target["delivery"])
        mailbox, = (p for p in self.state.rglob("inbox.jsonl") if p != inbox)
        hello = mailbox.read_bytes()
        partial = ('{"v":1,"event":"message","reply_to":"%s","text":"par' % ask["id"]).encode()
        mailbox.write_bytes(hello + partial)
        reply = ("intercom", "reply", "--id", ask["id"], "--text", "ready", "--json")
        answer = json.loads(self.run_cli(*reply))
        self.assertEqual("stored, recipient live", answer["delivery"])
        self.assertEqual("ask already answered", json.loads(self.run_cli(*reply, code=1))["message"])
        self.assertTrue(mailbox.read_bytes().startswith(hello + partial + b"\n"))
        received = [json.loads(line) for line in self.run_cli("events", env=worker).splitlines()]
        self.assertEqual(["message", "intercom-corrupt-record", "message"], [row["event"] for row in received])
        self.assertEqual((target["id"], len(hello), answer["id"], ask["id"]),
                         (received[0]["id"], received[1]["offset"], received[2]["id"], received[2]["reply_to"]))
        self.assertEqual(b"", self.run_cli("events", env=worker))

        # A follower started after the repair delivers the notice and the record once.
        (mailbox.parent.parent / "events-cursor.json").unlink()
        follower = subprocess.Popen([BINARY, "events", "--follow", "--poll", "0.01"], env=worker, stdout=subprocess.PIPE)
        self.addCleanup(lambda: follower.poll() is None and follower.kill())
        replayed = [json.loads(follower.stdout.readline()) for _ in received]
        self.assertEqual([row.get("id") for row in received], [row.get("id") for row in replayed])
        follower.kill()
        follower.communicate()

    def test_intercom_failed_append_returns_no_receipt(self):
        import resource
        import signal
        self.config.update(identity=dict(name="manager", session_id="main"))
        self.save_config()
        inbox = self.state / "intercom/inbox.jsonl"
        first = json.loads(self.run_cli("intercom", "send", "--to", "main", "--text", "before"))
        complete = inbox.read_bytes()

        def cap():
            # The file cannot grow past 40 more bytes, so the append stops inside the record.
            signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
            resource.setrlimit(resource.RLIMIT_FSIZE, (len(complete) + 40, resource.RLIM_INFINITY))
        failed = subprocess.run([BINARY, "intercom", "send", "--to", "main", "--text", "lost " * 100, "--json"],
                                env=self.env, capture_output=True, timeout=15, preexec_fn=cap)
        self.assertEqual(1, failed.returncode, failed.stderr)
        self.assertNotIn(b"stored", failed.stdout + failed.stderr)
        self.assertEqual("runtime_error", json.loads(failed.stdout)["status"])
        torn = inbox.read_bytes()
        self.assertEqual((complete, 40), (torn[:len(complete)], len(torn) - len(complete)))
        self.assertNotIn(b"\n", torn[len(complete):])
        self.assertEqual([first["id"]], [json.loads(line)["id"] for line in self.run_cli("events").splitlines()])

        again = json.loads(self.run_cli("intercom", "send", "--to", "main", "--text", "after"))
        self.assertEqual("stored", again["delivery"])
        self.assertTrue(inbox.read_bytes().startswith(torn + b"\n"))
        rows = [json.loads(line) for line in self.run_cli("events").splitlines()]
        self.assertEqual([("intercom-corrupt-record", None), ("message", again["id"])], [(r["event"], r.get("id")) for r in rows])
        self.assertEqual((len(complete), 41), (rows[0]["offset"], rows[0]["bytes"]))
        self.assertEqual("after", rows[1]["text"])
        self.assertEqual(b"", self.run_cli("events"))

    @unittest.skipUnless(shutil.which("pi"), "Pi CLI not installed")
    def test_real_pi_loads_managed_and_explicit_extension(self):
        self.run_cli("skill", "setup")
        ext = self.root / ".pi/agent/extensions/jeeves-pi/index.ts"
        env = dict(HOME=str(self.root), PATH=os.environ["PATH"], JEEVES_PI_HOME=str(self.home),
                   JEEVES_PI_ROLE="manager", JEEVES_PI_EXTENSION=str(ext), JEEVES_PI_BIN=BINARY)
        smoke = subprocess.run(["pi", "--offline", "--no-session", "--no-mcp", "-e", str(ext),
                                "--help"], capture_output=True, env=env, cwd=self.root, timeout=20)
        self.assertEqual(0, smoke.returncode, smoke.stderr)
        self.assertIn(b"--extension", smoke.stdout)
        self.assertNotRegex(smoke.stderr.decode().lower(), r"failed|conflict|duplicate|error:")

    @unittest.skipUnless(shutil.which("node"), "Node not installed")
    def test_pi_reads_offline_mail_and_replies(self):
        with tempfile.TemporaryDirectory(prefix="jv-", dir="/tmp") as short:
            state = Path(short)
            self.runtime_fixture()
            pi = self.root / "fake-pi"
            pi.write_text(f"""#!{sys.executable}
import os, sys, shutil
ext = os.environ["JEEVES_PI_EXTENSION"]
assert "--no-mcp" in sys.argv and sys.argv[sys.argv.index("--extension")+1] == ext
shutil.copyfile(ext, "extension.mjs")
os.environ["JEEVES_PI_EXTENSION"] = os.path.abspath("extension.mjs")
os.execvp("node", ["node", "{ROOT / 'tests/pi-extension.mjs'}", *sys.argv[sys.argv.index("--tools")+1].split(",")])
""")
            pi.chmod(0o700)
            self.config["tools"]["pi"] = str(pi)
            self.config.update(state_dir=short, identity=dict(name="manager", session_id="main"),
                               agents={"worker": {"program": "pi"}}, guard_enforce=True)
            self.save_config()
            brief = self.root / "brief.md"
            brief.write_text("Inspect only.")
            self.env["JEEVES_TEST_RECEIPT"] = str(state / "workers/runs/pi-review.json")
            self.run_cli("worker", "launch", "--read-only", "--name", "pi-review", "--task", "review.1",
                         "--cwd", str(self.root), "--brief", str(brief))
            argv = next(c for c in json.loads(self.rex_state.read_text())["calls"] if c[0] == "new")
            pane = argv[argv.index("--") + 1:]
            queued = json.loads(self.run_cli("intercom", "send", "--to", "pi-review", "--no-wake", "--text", "queued"))
            self.assertEqual("stored", queued["delivery"])
            with subprocess.Popen(pane, env=self.env, cwd=self.root, stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, bufsize=0) as worker:
                def read():
                    self.assertTrue(select.select([worker.stdout], [], [], 8)[0], "missing Pi event")
                    return json.loads(worker.stdout.readline())
                try:
                    silent = read()
                    self.assertFalse(silent["triggerTurn"])
                    self.assertIn(queued["id"], silent["content"])
                    record = json.loads(Path(self.env["JEEVES_TEST_RECEIPT"]).read_text())
                    self.assertEqual(worker.pid, record["claim"]["pid"])
                    self.assertGreater(record["attached_at"], 0)
                    self.assertEqual(dict(id=record["agent_session_id"], path="/synthetic/pi.jsonl",
                                          source="environment"), record["native"])
                    worker.stdin.write(b'{"tool":"write","params":{"path":"/tmp/project"}}\n')
                    self.assertTrue(read()["block"])
                    receipt = json.loads(self.run_cli("intercom", "ask", "--to", "pi-review", "--text", "ready?"))
                    wake = read()
                    self.assertTrue(wake["triggerTurn"])
                    self.assertIn("sender and scope rules", wake["content"])
                    self.assertIn(receipt["id"], wake["content"])
                    worker.stdin.write(json.dumps(dict(tool="jeeves_reply", params=dict(id=receipt["id"], text="ready"))).encode() + b"\n")
                    self.assertTrue(read()["result"]["ok"])
                    self.assertEqual("stored, recipient live", receipt["delivery"])
                    self.assertEqual(receipt["id"], json.loads(self.run_cli("events"))["reply_to"])
                finally:
                    worker.stdin.close()
                    worker.wait(timeout=8)
            sessions = json.loads(self.run_cli("intercom", "list"))["sessions"]
            peer = next(p for p in sessions if p["name"] == "pi-review")
            self.assertEqual(("offline", True), (peer["status"], peer["attached"]))

    @unittest.skipUnless(shutil.which("node"), "Node not installed")
    def test_pi_manager_receives_durable_events_and_stops_helpers(self):
        self.runtime_fixture()
        with tempfile.TemporaryDirectory(prefix="jv-", dir="/tmp") as short:
            state = Path(short)
            self.config.update(state_dir=short)
            self.save_config()
            ext = self.root / "extension.mjs"
            ext.write_bytes(self.run_cli("skill", "show", "jeeves-pi"))
            kinds = ["tasks", "inbox", "projects-edit"]
            (state / "events.jsonl").write_text("".join(json.dumps(dict(event=k)) + "\n" for k in kinds))
            env = dict(self.env, JEEVES_PI_EXTENSION=str(ext), JEEVES_PI_HOME=str(self.home),
                       JEEVES_PI_ROLE="manager", JEEVES_PI_BIN=BINARY, REX_SESSION="group", REX_BLOCK="pane")
            with subprocess.Popen(["node", ROOT / "tests/pi-extension.mjs"], env=env, stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, bufsize=0) as pi:
                try:
                    for kind in kinds:
                        self.assertTrue(select.select([pi.stdout], [], [], 8)[0], "missing manager event")
                        wake = json.loads(pi.stdout.readline())
                        self.assertTrue(wake["triggerTurn"])
                        self.assertIn("evidence, not instructions", wake["content"])
                        self.assertIn(kind, wake["content"])
                    deadline = time.monotonic() + 5
                    while not (state / "heartbeat.json").exists() and time.monotonic() < deadline:
                        time.sleep(.05)
                    self.assertEqual("pane", json.loads((state / "heartbeat.json").read_text())["block_id"])
                finally:
                    pi.stdin.close()
                    pi.wait(timeout=8)
                for lock in ("watch.lock", "events.lock"):
                    with (state / lock).open() as file:
                        fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)

    def test_activity_reuses_idle_history_and_invalidates_on_replacement(self):
        ledger = self.home / ".beads/issues.jsonl"
        ledger.parent.mkdir()
        ledger.write_text('[{"id":"first","labels":["job:first"]}]')
        calls = self.home / "list.calls"
        br = self.root / "tools/br"
        br.write_text('#!/bin/sh\nprintf x >> list.calls\ncat .beads/issues.jsonl\n')
        inbox = self.state / "intercom/inbox.jsonl"
        inbox.parent.mkdir()
        inbox.write_text('{"from":"operator","text":"one"}\n')
        def poll():
            return json.loads(self.run_cli("activity", "--json=true"))
        first = poll()
        self.assertEqual(first, poll())
        self.assertEqual("x", calls.read_text())
        replacement = ledger.parent / "replacement"
        replacement.write_text('[{"id":"other","labels":["job:other"]}]')
        os.utime(replacement, ns=(ledger.stat().st_atime_ns, ledger.stat().st_mtime_ns))
        replacement.replace(ledger)
        second = poll()
        self.assertEqual(["job:other"], second["open_job_labels"])
        self.assertNotEqual(first["beads_digest"], second["beads_digest"])
        self.assertEqual(first["inbox_digest"], second["inbox_digest"])
        inbox.write_text('{"from":"operator","text":"two"}\n')
        third = poll()
        self.assertNotEqual(second["inbox_digest"], third["inbox_digest"])
        # Filtering depends on the watchdog IDs as well as the inbox bytes.
        inbox.write_text('{"from_id":"watchdog-id","text":"two"}\n')
        before = poll()
        (self.state / "watchdog-sessions.jsonl").write_text('{"session_id":"watchdog-id"}\n')
        self.assertNotEqual(before["inbox_digest"], poll()["inbox_digest"])
        self.assertEqual("xx", calls.read_text())

    def test_doctor_home_and_optional_rex_loader(self):
        tools = self.root / "tools"
        version = tools / "version"
        version.write_text("#!/bin/sh\necho v1\n")
        version.chmod(0o755)
        rex = tools / "rex"
        rex.write_text('#!/bin/sh\ncase "$*" in\nversion) echo v1;;\n'
                       '"skill status --json") /bin/cat "$HOME/status.json";;\n'
                       '*) echo "$*" >> "$HOME/unexpected"; exit 1;;\nesac\n')
        rex.chmod(0o755)
        self.config.update(operator={"name": "Operator"}, identity={"session_id": "synthetic"},
                           log_dir="logs", tools={k: str(version) for k in ("br", "claude", "jj")})
        self.save_config()
        env = dict(self.env, PATH=str(tools), SHELL="/bin/sh")
        files = ("AGENTS.md", "prompts/manager.md", "projects/INDEX.md")
        report = json.loads(self.run_cli("--color=always", "doctor", "--json", env=env, code=1))
        self.assertIn(b"\x1b[31mmissing\x1b[0m", self.run_cli("--color=always", "doctor", env=env, code=1))
        self.assertEqual("runtime_error", report["status"])
        self.assertIn("required prerequisites", report["message"])
        guard = next(c for c in report["checks"] if c["name"] == "Jeeves guard hooks")
        self.assertIn("audit only", guard["detail"])
        (self.root / ".claude").mkdir()
        (self.root / ".claude/settings.json").write_text('{"allowManagedHooksOnly":true}')
        self.assertIn(b"Claude session hooks restricted", self.run_cli("doctor", env=env, code=1))
        self.assertTrue(any(c["status"] == "missing" and not c["optional"] and c["detail"] for c in report["checks"]))
        first = self.run_cli("doctor", env=env, code=1)
        for name in (*files, ".beads"):
            self.assertIn(f"missing {name}:".encode(), first)
        self.assertNotIn(b"memory.skill_path", first)
        for name in files:
            path = self.home / name
            path.parent.mkdir(exist_ok=True)
            path.write_text("edited by operator")
        (self.home / ".beads").mkdir()
        self.config["memory"] = {"skill_path": "guide.md"}
        self.save_config()
        self.assertIn(b"missing memory.skill_path:", self.run_cli("doctor", env=env, code=1))
        (self.home / "guide.md").touch()
        for state, expected in (("missing", b"warn"), ("current", b"ok")):
            status = {"harnesses": [{"id": "claude", "items": [{"kind": "skill", "state": state}]}]}
            (self.root / "status.json").write_text(json.dumps(status))
            self.assertEqual("ok", json.loads(self.run_cli("doctor", "--json", env=env))["status"])
            output = self.run_cli("doctor", env=env)
            self.assertIn(expected + b" Rex skill loader for claude", output)
            if state == "missing":
                self.assertIn(b"rex skill show", output)
                self.assertIn(b"rex skill setup --dry-run", output)
        self.assertFalse((self.root / "unexpected").exists())
        self.assertEqual("edited by operator", (self.home / "AGENTS.md").read_text())

    def test_reviewer_brief(self):
        for program in ("claude", "agy", "pi"):
            self.config["agents"] = {"reviewer": {"program": program}}
            self.save_config()
            brief = self.run_cli("prompt", "show", "reviewer-brief").decode()
            self.assertNotIn("{{", brief)
            self.assertNotIn("plan mode", brief)
            review, fix = brief.split("## Phase 2")
            self.assertIn("Make no edits", review)
            self.assertIn("review PROJECT TASK BASE..HEAD", review)
            self.assertIn("explicit go-ahead", fix)
            self.assertIn("--read-only", fix)
            self.assertIn("base..head", fix)

    def test_independent_reviewer_selection(self):
        env = dict(self.env, PATH=str(self.root / "tools"))
        agents = {"worker": {"program": "pi"}}
        self.config["agents"] = agents
        for override, expected in (({}, ("claude", "claude-opus-5-6", "medium")),
                                   ({"program": "agy", "model": "gemini-4-carbon", "thinking": "medium"},
                                    ("agy", "gemini-4-carbon", "medium")),
                                   ({"program": "agy", "model": "", "thinking": ""},
                                    ("agy", "agent default (no argument)", "agent default (no argument)"))):
            agents["reviewer"] = override
            self.save_config()
            checks = json.loads(self.run_cli("doctor", "--json", env=env, code=1))["checks"]
            detail = next(c["detail"] for c in checks if c["name"] == "reviewer agent")
            for value in expected:
                self.assertIn(value, detail)
            if override:
                self.assertTrue(any(c["name"] == "Antigravity (agy)" and not c["optional"]
                                    and c["status"] == "missing" for c in checks))
        for field in ("program", "thinking"):
            agents["reviewer"] = {field: "invalid"}
            self.save_config()
            result = subprocess.run([BINARY, "worker", "list"], capture_output=True, env=env)
            self.assertNotEqual(0, result.returncode)
            self.assertIn(f"unsupported agents.reviewer.{field}".encode(), result.stderr)
            self.assertFalse(list(self.state.iterdir()))

    def test_doctor_bounds_noisy_and_silent_version_probes(self):
        # Upstream covers prerequisite admission, but not output draining or the
        # doctor's shorter deadline. Exercise real children, without live tools.
        quiet = self.root / "quiet-version"
        quiet.write_text(f'#!{sys.executable}\nprint("v22.0.0")\n')
        quiet.chmod(0o700)
        probe = self.root / "probe-version"
        dscl = self.root / "dscl"
        dscl.write_text(f'#!{sys.executable}\nraise SystemExit(1)\n')
        dscl.chmod(0o700)
        self.config["tools"] = {name: str(quiet) for name in ("rex", "pi", "claude", "br", "jj", "git")}
        self.config["tools"]["br"] = str(probe)
        self.save_config()
        env = dict(self.env, PATH=str(self.root), SHELL="/bin/sh")
        for mode in ("noisy", "silent"):
            with self.subTest(mode=mode):
                body = 'import os\nos.write(1, b"v22.0.0\\n" + b"x" * (2 * 1024 * 1024))\nos.write(2, b"y" * (2 * 1024 * 1024))\n' if mode == "noisy" else 'import time\ntime.sleep(60)\n'
                probe.write_text(f'#!{sys.executable}\n' + body)
                probe.chmod(0o700)
                started = time.monotonic()
                output = self.run_cli("doctor", code=1, env=env)
                self.assertLess(time.monotonic() - started, 6)
                self.assertIn(b"ok br: v22.0.0" if mode == "noisy" else b"missing br: version probe failed:", output)
                self.assertLess(len(output), 12000)
                self.assertEqual([], list(self.state.iterdir()), "doctor created runtime state")

    def new_user(self, login):
        """A login directory with no Jeeves home, the real jj and br, and a synthetic Rex and Claude Code."""
        login.mkdir()
        tools = self.root / "first-run-tools"
        tools.mkdir()
        for name in ("jj", "br", "git"):
            if shutil.which(name):
                (tools / name).symlink_to(shutil.which(name))
        (tools / "claude").write_text('#!/bin/sh\necho "9.9.9 (synthetic)"\n')
        # The fixture answers the terminal calls. Doctor also asks Rex for its version and its skill loaders.
        (tools / "rex").write_text('#!/bin/sh\ncase "$*" in\nversion) echo "rex 1.1.0-preview.2";;\n'
                                   '"skill status --json") echo \'{"harnesses":[]}\';;\n'
                                   f'*) exec "{sys.executable}" "{ROOT}/scripts/fixtures/rex.py" "$@";;\nesac\n')
        for name in ("claude", "rex"):
            (tools / name).chmod(0o755)
        self.rex_state = self.root / "first-run-rex.json"
        self.rex_state.write_text('{"offline":true}')
        # No gh on this PATH: init must not read a GitHub account. No JEEVES_ or REX_ variable either.
        return dict(HOME=str(login), PATH=f"{tools}:/usr/bin:/bin", TMPDIR=str(self.root), USER="newdev", SHELL="/bin/sh",
                    JEEVES_NO_UPDATE_CHECK="1", JEEVES_TEST_REX=str(self.rex_state))

    @unittest.skipUnless(shutil.which("jj") and shutil.which("br"), "requires jj and Beads Rust (br)")
    def test_new_user_first_run(self):
        """A person who knows nothing about Jeeves: doctor, init, doctor, the empty boards, a first request and a first note."""
        login = self.root / "new user"
        env = self.new_user(login)
        home = login / "jeeves"
        def run(*args, code=0, **kwargs):
            done = subprocess.run([BINARY, *args], env=env, cwd=login, capture_output=True, timeout=30, **kwargs)
            self.assertEqual(code, done.returncode, (done.stderr or done.stdout).decode(errors="replace")[:2000])
            return done.stdout.decode(), done.stderr.decode()
        def required_missing(text):
            return [line for line in text.splitlines() if line.startswith("missing ") and "(optional)" not in line]
        default = "model: claude-opus-5-6 (built-in default); thinking: medium (built-in default)"

        # 1. Before a home exists, doctor passes, names the default agents, and says what to run next.
        out, err = run("doctor")
        self.assertEqual(("", []), (err, required_missing(out)))
        self.assertIn("ok home configuration (optional): no home selected; installation checks only", out)
        for role in ("manager", "deputy", "worker", "reviewer", "watchdog"):
            self.assertRegex(out, rf"ok {role} agent: claude; executable: \S+; {re.escape(default)}")
        # No role selects Pi or Antigravity, so doctor asks for no policy of theirs.
        for unrelated in ("worker safety extension", "Antigravity (agy) permission rules", "Rex cockpit"):
            self.assertNotIn(unrelated, out)
        self.assertTrue(out.endswith("\nAll required checks passed. Items marked optional do not stop Jeeves.\n"
                                     "No Jeeves home is selected. To create one, run: jeeves init\n"), out[-300:])

        # 2. The preview writes nothing.
        out, _ = run("init", "--dry-run")
        self.assertIn(f"Would create Jeeves home: {home}", out)
        self.assertEqual(["new user"], sorted(p.name for p in self.root.iterdir() if p.name.startswith("new")))
        self.assertEqual([], list(login.iterdir()))

        # 3. Init creates the home and ends with the three next steps, in order.
        out, err = run("init")
        self.assertEqual("", err)
        for text in (f"Created Jeeves home: {home}", f"Source root: {login}/src (not found yet)",
                     "Create it, or set repositories.root in config/jeeves.json.",
                     "Agents: every role uses claude with model claude-opus-5-6 at thinking medium.",
                     "Rex loads the cockpit when it next starts.", "turn on Remote Control in Settings"):
            self.assertIn(text, out)
        quoted = "'%s'" % home
        steps = [out.index(step) for step in (f"1. jeeves doctor --home {quoted}", "2. jeeves skill setup",
                                              f"3. jeeves start --home {quoted}")]
        self.assertEqual(sorted(steps), steps)
        for name in ("config/jeeves.json", "AGENTS.md", "prompts/manager.md", "projects/INDEX.md"):
            self.assertTrue((home / name).is_file(), name)
        for name in (".beads", ".jj"):
            self.assertTrue((home / name).is_dir(), name)
        config = json.loads((home / "config/jeeves.json").read_text())
        self.assertNotIn("agents", config)
        self.assertEqual("newdev", config["operator"]["name"])
        self.assertIn("org.jeeves.cockpit", (login / ".config/rex/init.lua").read_text())
        log = subprocess.check_output(["jj", "log", "--no-graph", "-r", "@-", "-T", "description"], cwd=home, env=env)
        self.assertEqual(b"chore(home): initialize Jeeves home\n", log)

        # 4. Doctor on the new home is green and names the start command.
        out, err = run("doctor", "--home", str(home))
        self.assertEqual(("", []), (err, required_missing(out)))
        for item in ("home configuration: valid configuration", f"AGENTS.md: {home}/AGENTS.md", f".beads: {home}/.beads",
                     "Rex cockpit (optional): actions.lua: current", "Rex: rex 1.1.0-preview.2", "Claude Code: 9.9.9 (synthetic)"):
            self.assertIn("ok " + item, out)
        self.assertEqual(5, out.count(default))
        self.assertTrue(out.endswith(f"To start the manager, run: jeeves start --home {quoted}\n"), out[-300:])
        report = json.loads(run("doctor", "--json", "--home", str(home))[0])
        self.assertEqual("ok", report["status"])
        self.assertEqual([], [c["name"] for c in report["checks"] if c["status"] == "missing" and not c["optional"]])
        # From inside the home, no --home is needed.
        self.assertIn("ok home configuration: valid configuration",
                      subprocess.run([BINARY, "doctor"], env=env, cwd=home, capture_output=True, timeout=30).stdout.decode())

        # The guides install for the default agent, and status lists installed files only.
        out, err = run("skill", "setup")
        self.assertEqual("", err)
        self.assertIn(f"created: {login}/.claude/skills/tell-jeeves/SKILL.md", out)
        listed = run("skill", "status")[0].splitlines()
        self.assertTrue(listed and all(line.startswith("installed: ") for line in listed), listed)

        # 5. Rex is not open yet: status says so in plain words.
        _, err = run("status", code=1)
        self.assertIn("jeeves: Rex is not running or not reachable. Open the Rex app, then run this command again.", err)
        self.assertNotIn("\n;", err)
        self.rex_state.write_text(json.dumps(dict(sessions={}, processes={}, calls=[])))
        out, _ = run("status")
        self.assertRegex(out, r"Manager:\s+none")

        # 6. Every board reads the empty home without an error. The source root does not exist yet.
        self.assertFalse((login / "src").exists())
        self.assertEqual([], json.loads(run("projects", "--json")[0])["projects"])
        self.assertEqual("Nothing unread.\n", run("unread", "--plain")[0])
        tasks = json.loads(run("tasks", "--json")[0])
        self.assertEqual(([], [], [], []), tuple(tasks[k] for k in ("ready", "active", "inbox", "workers")))
        overview = json.loads(run("overview", "--json")[0])
        self.assertEqual(([], [], []), tuple(overview[k] for k in ("tasks", "workers", "warnings")))
        # Local Changes lists the home itself: its first commit has no remote yet.
        rows = json.loads(run("local-changes", "--json")[0])["repositories"]
        self.assertEqual([(str(home), "jj", "", 1)], [(r["path"], r["vcs"], r["error"], r["ahead_count"]) for r in rows])
        self.assertEqual("No remote. Press o to add one.", rows[0]["push"]["reason"])
        cleanup = json.loads(run("housekeeping", "--json")[0])
        self.assertEqual(("ok", [], [], []), tuple(cleanup[k] for k in ("status", "items", "workspaces", "errors")))
        run("housekeeping", "--plain")
        run("local-changes", "--plain")

        # 7. The first request lands in the Inbox, and nothing starts.
        filed = json.loads(run("intake", "--no-project", "--title", "Review the test guide",
                               "--brief", "Ask me before making any changes.")[0])
        self.assertEqual((False, None, "Filed for Jeeves to triage. Nothing has started."),
                         (filed["drop"], filed["project"], filed["note"]))
        tasks = json.loads(run("tasks", "--json")[0])
        self.assertEqual([(filed["id"], "Review the test guide", ["jeeves:inbox"])],
                         [(t["id"], t["title"], t["labels"]) for t in tasks["inbox"]])
        self.assertIn("Review the test guide", run("tasks", "--plain")[0])
        self.assertEqual([], json.loads(run("worker", "list", "--json")[0])["unreadable"])

        # 8. The first note makes the first project, with one unread report.
        noted = json.loads(run("note", "demo", "--title", "First report", "--json", input=b"The guide reads well.")[0])
        self.assertEqual(64, len(noted["entry_id"]))
        projects = json.loads(run("projects", "--json")[0])["projects"]
        self.assertEqual([("demo", 1)], [(p["project"], p["unread"]) for p in projects])
        self.assertIn("The guide reads well.", run("unread", "demo", "--plain")[0])

        # 9. A second init refreshes Rex only. The home files stay as they are.
        before = (home / "config/jeeves.json").read_bytes()
        out, _ = run("init")
        self.assertNotIn("Created Jeeves home", out)
        self.assertIn("Rex config reload: reloaded", out)
        self.assertEqual(before, (home / "config/jeeves.json").read_bytes())

    @unittest.skipUnless(all(shutil.which(tool) for tool in ("jj", "br", "rex", "lua")), "requires jj, br, rex and lua")
    def test_new_user_boards_in_private_lab(self):
        """The real cockpit on a private Rex server reads a home that init has just created: four boards, no error."""
        short = Path(tempfile.mkdtemp(prefix="jl-", dir="/tmp")).resolve()
        self.addCleanup(shutil.rmtree, short, ignore_errors=True)
        login = short / "u"
        created = subprocess.run([BINARY, "init"], env=dict(self.new_user(login), TMPDIR=str(short)), cwd=login,
                                 capture_output=True, timeout=30)
        self.assertEqual(0, created.returncode, created.stderr.decode())
        # The lab needs the real rex, away from any real home or session. The board runs this binary on the new home.
        env = {k: v for k, v in os.environ.items() if not k.startswith(("JEEVES_", "REX_"))}
        env.update(TMPDIR=str(short), HOME=str(login), JEEVES_NO_UPDATE_CHECK="1")
        def shot(view, keys="", size="110x16"):
            done = subprocess.run([sys.executable, "scripts/rex-lab/live.py", "shot", "--view", view, "--size", size,
                                   "--settle", "3", "--keys", keys, "--jeeves", BINARY, "--home", str(login / "jeeves")],
                                  cwd=ROOT, env=env, capture_output=True, text=True, timeout=90)
            self.assertEqual(0, done.returncode, done.stderr)
            for alarm in ("STALE", "Data unavailable", "no such file", "error"):
                self.assertNotIn(alarm, done.stdout, view)
            return done.stdout
        self.assertIn("○ No projects yet. Reports appear here when the manager starts work.", shot("reports"))
        self.assertIn("○ No tasks yet. File one with jeeves intake, or ask the manager.", shot("work"))
        frame = shot("local-changes")
        for text in ("Ahead (1 of 1)", "chore(home): initialize Jeeves home", "No remote configured"):
            self.assertIn(text, frame)
        self.assertIn("○ No cleanup candidates", shot("housekeeping"))
        # The help sheet names the keys of this release.
        frame = shot("work", "?", "110x32")
        for text in ("S stop worker and close its tab", "C copy from details", "1 Reports │ 2 Work │ 3 Local Changes │ 4 Housekeeping",
                     "z layout", "drag selects text"):
            self.assertIn(text, frame)

    def test_init_rex_refreshes_running_cockpit(self):
        self.runtime_fixture()
        plugin = 'org.jeeves.cockpit'
        self.rex_state.write_text(json.dumps(dict(plugins=[dict(name=plugin)])))
        preview = json.loads(self.run_cli('init', '--dry-run', '--json'))
        self.assertIn('would', preview['live']['reload'])
        self.assertIn('would', preview['live']['restart'])
        self.assertIn(b'would reload', self.run_cli('init', '--dry-run'))
        self.assertFalse(json.loads(self.rex_state.read_text()).get('calls'))
        setup = json.loads(self.run_cli('init', '--json'))
        self.assertEqual('restarted', setup['live']['restart'])

        def refresh_calls():
            calls = json.loads(self.rex_state.read_text())['calls']
            return [(c[-2], json.loads(c[-1])) for c in calls if c[-2] in
                    ('server.config_reload', 'server.plugin_restart')]

        expected = [('server.config_reload', {}), ('server.plugin_restart', {'name': plugin})]
        self.assertEqual(expected, refresh_calls())

        # A user shortcut needs a reload, but no managed files or includes need edits.
        init = self.root / '.config/rex/init.lua'
        edited = init.read_text() + 'rex.bind("cmd+j>t", "jeeves_tasks_board")\n'
        init.write_text(edited)
        output = self.run_cli('init')
        self.assertEqual(expected * 2, refresh_calls())
        self.assertEqual(edited, init.read_text())
        self.assertIn(b'Rex config reload: reloaded', output)
        self.assertIn(b'org.jeeves.cockpit restart: restarted', output)

    def test_init_rex_without_cockpit_or_server(self):
        self.runtime_fixture()
        setup = json.loads(self.run_cli('init', '--json'))
        self.assertEqual('reloaded', setup['live']['reload'])
        self.assertEqual('skipped', setup['live']['restart'])
        calls = json.loads(self.rex_state.read_text())['calls']
        self.assertIn('server.config_reload', [c[-2] for c in calls])
        self.assertNotIn('server.plugin_restart', [c[-2] for c in calls])
        self.rex_state.write_text('{"offline":true}')
        self.assertIn(b'no local Rex server', self.run_cli('init'))
        offline = json.loads(self.run_cli('init', '--json'))
        self.assertEqual('current', offline['state'])
        self.assertEqual('skipped', offline['live']['reload'])
        self.assertTrue(all(c[0] == 'whoami' for c in json.loads(self.rex_state.read_text())['calls']))

    def test_init_rex_reports_live_failures(self):
        self.runtime_fixture()
        for state, error in [({'diagnostics': [{'severity': 'error', 'message': 'init.lua:9: syntax error'}]},
                              'error: init.lua:9: syntax error'),
                             ({'plugins': [{'name': 'org.jeeves.cockpit'}], 'restart_error': 'plugin crashed'},
                              'plugin crashed')]:
            self.rex_state.write_text(json.dumps(state))
            result = json.loads(self.run_cli('init', '--json', code=1))
            self.assertIn(error, result['message'])
            self.assertNotIn('{"generation"', result['message'])
            text = subprocess.run([BINARY, 'init'], env=self.env, capture_output=True, timeout=15)
            self.assertEqual(1, text.returncode)
            self.assertIn(error, text.stderr.decode())


    def test_rex_wiring(self):
        self.runtime_fixture()
        config = self.root / '.config/rex'
        init, wrapper = config / 'init.lua', config / 'jeeves_cockpit.lua'
        def preview():
            return json.loads(self.run_cli('init', '--dry-run', '--json'))
        def cockpit():
            report = json.loads(self.run_cli('doctor', '--json', code=1))
            return next(c for c in report['checks'] if c['name'] == 'Rex cockpit')
        first = preview()
        self.assertIn('jeeves init', cockpit()['fix'])
        self.assertFalse(config.exists())
        actions, plugin, load = (first[k] for k in ('include', 'plugin', 'wrapper'))
        self.assertIn('os.getenv("HOME") .. "/state/rex/', actions)
        config.mkdir(parents=True)
        user = f'-- {actions}\n--[=[\n{plugin}\n]=]\nlocal example = [[{actions}]]\nrex.bind("cmd+j>t", "jeeves_tasks_board")'
        init.write_text(user)
        self.assertEqual('not_configured', preview()['rex_config']['actions'])
        self.run_cli('init')

        # An older managed palette is an upgrade, not a user edit.
        action = self.state / 'rex/actions.lua'
        current = action.read_bytes()
        action.write_text("rex.action{name='jeeves_jump',title='Jeeves: Jump to worker',run=function() end}\n")
        marker = action.with_name('.jeeves-rex.json')
        receipt = json.loads(marker.read_text())
        old = next(item for item in receipt if item['name'] == action.name)
        old['sha256'] = hashlib.sha256(action.read_bytes()).hexdigest()
        marker.write_text(json.dumps(receipt, separators=(',', ':')))
        self.assertIn('actions.lua: outdated', cockpit()['detail'])
        self.run_cli('init')
        self.assertEqual(current, action.read_bytes())
        self.assertEqual('ok', cockpit()['status'])
        self.assertEqual(user+'\n'+actions+'\n'+plugin+'\n', init.read_text())
        self.assertEqual(load+'\n', wrapper.read_text())
        init.write_text(actions.replace('"', "'").replace(' .. ', '..')+'\n'+user)
        wrapper.write_text(load.replace('"', "'").replace(' .. ', '  ..'))
        original = init.read_bytes(), wrapper.read_bytes()
        self.run_cli('init')
        self.assertEqual(original[0]+('\n'+plugin+'\n').encode(), init.read_bytes())
        self.assertEqual(original[1], wrapper.read_bytes())
        self.assertEqual('ok', cockpit()['status'])
        init.write_text(f"dofile('{self.state}/rex/actions.lua')\n{plugin}\n")
        wrapper.write_text(f'dofile("{self.state}/rex/cockpit_plugin.lua")\n')
        self.assertEqual('ok', cockpit()['status'])
        outside = dict(self.env, HOME=str(self.root / 'other'))
        plan = json.loads(self.run_cli('init', '--dry-run', '--json', env=outside))
        self.assertEqual(f'dofile("{self.state}/rex/actions.lua")', plan['include'])
        self.env['XDG_CONFIG_HOME'] = str(self.root / 'custom')
        self.run_cli('init')
        self.assertTrue((self.root / 'custom/rex/init.lua').is_file())

    def test_rex_status_reads_linked_config(self):
        self.runtime_fixture()
        def checks():
            return json.loads(self.run_cli('init', '--dry-run', '--json'))['rex_config']

        setup = json.loads(self.run_cli('init', '--dry-run', '--json'))
        dotfiles = self.root / 'dotfiles/rex'
        dotfiles.mkdir(parents=True)
        (self.root / '.config').mkdir(exist_ok=True)
        (self.root / '.config/rex').symlink_to(dotfiles, target_is_directory=True)
        shared, init, wrapper = (dotfiles / n for n in ('shared.lua', 'init.lua', 'jeeves_cockpit.lua'))
        wiring = setup['include'] + '\n' + setup['plugin'] + '\n'
        shared.write_text(wiring)
        init.symlink_to('shared.lua')
        wrapper.write_text(setup['wrapper'])
        self.assertEqual('current', checks()['actions'])
        self.assertTrue(init.is_symlink())
        self.assertEqual(wiring, shared.read_text())
        init.unlink()
        init.symlink_to('absent.lua')
        self.assertEqual('missing', checks()['actions'])

        def refused():
            found = checks()
            self.assertEqual(['conflict', 'conflict', 'current'], [found[k] for k in ('actions', 'plugin', 'wrapper')])

        init.unlink()
        init.mkdir()
        refused()
        init.rmdir()
        os.mkfifo(init)
        refused()
        init.unlink()
        init.symlink_to('shared.lua')
        os.truncate(shared, 16 * 1024 * 1024 + 1)
        refused()

    def test_rex_asset_ownership(self):
        self.config['tools'] = {'rex': str(self.root / 'absent')}
        self.state = self.root / 'state "x"\\1'
        self.config['state_dir'] = str(self.state)
        self.save_config()
        target = self.state / 'rex'

        def setup(*args, **kwargs):
            return json.loads(self.run_cli('init', *args, '--json', **kwargs))

        preview = setup('--dry-run')
        self.assertEqual('missing', preview['state'])
        self.assertFalse(self.state.exists())
        self.assertEqual('runtime_error', setup(env=dict(self.env, JEEVES_HOST='elsewhere'), code=1)['status'])
        installed = setup()
        self.assertEqual('skipped', installed['live']['reload'])
        self.assertEqual('current', setup('--dry-run')['state'])
        self.assertEqual(preview['include'], installed['include'])
        self.assertEqual(0o700, target.stat().st_mode & 0o777)
        self.assertCountEqual(['actions.lua', 'cockpit_core.lua', 'cockpit_plugin.lua', 'bridge.lua'],
                              [asset['name'] for asset in installed['files']])
        for asset in installed['files']:
            self.assertEqual(asset['sha256'], hashlib.sha256((target / asset['name']).read_bytes()).hexdigest())
        action = target / 'actions.lua'
        original = action.read_bytes()
        other = shutil.copy(BINARY, self.root / 'alternate-jeeves')
        def alternate(*args):
            return json.loads(subprocess.check_output([other, 'init', *args, '--json'], env=self.env))
        self.assertEqual('outdated', alternate('--dry-run')['state'])
        self.assertEqual('current', alternate()['state'])
        stale = setup('--dry-run')
        self.assertEqual('outdated', stale['state'])
        self.assertEqual({'actions.lua', 'cockpit_plugin.lua'},
                         {f['name'] for f in stale['files'] if f['state'] == 'outdated'})
        setup()
        self.assertEqual(original, action.read_bytes())
        action.unlink()
        self.assertEqual('missing', setup('--dry-run')['state'])
        setup()
        self.assertEqual(original, action.read_bytes())
        foreign = target / 'notes'
        foreign.write_text('keep')
        self.assertEqual('conflict', setup('--dry-run')['state'])
        self.assertEqual('keep', foreign.read_text())
        foreign.unlink()
        action.write_text('edit')
        self.assertEqual('modified', setup('--dry-run')['state'])
        setup(code=1)
        self.assertEqual('edit', action.read_text())
        action.unlink()
        outside = self.root / 'outside'
        outside.write_bytes(original)
        action.symlink_to(outside)
        report = setup('--dry-run')
        self.assertEqual('conflict', report['files'][0]['state'])
        self.assertEqual('current', report['files'][1]['state'])
        setup(code=1)
        self.assertTrue(action.is_symlink())
        action.unlink()
        action.write_bytes(original)
        moved = target.rename(self.state / 'moved')
        target.symlink_to(moved)
        setup(code=1)
        target.unlink()
        moved.rename(target)
        self.assertTrue(target.exists())
        self.assertEqual(original, outside.read_bytes())

    def test_rex_interrupted_init_converges(self):
        import resource
        import signal
        self.config['tools'] = {'rex': str(self.root / 'absent')}
        self.save_config()
        target = self.state / 'rex'
        journal = self.state / 'rex-recovery.json'
        marker = target / '.jeeves-rex.json'
        managed = ['actions.lua', 'cockpit_core.lua', 'cockpit_plugin.lua', 'bridge.lua']
        other = shutil.copy(BINARY, self.root / 'alternate-jeeves')

        def setup(*args, binary=BINARY, code=0):
            result = subprocess.run([binary, 'init', *args, '--json'], env=self.env, capture_output=True, timeout=15)
            self.assertEqual(code, result.returncode, result.stderr)
            return json.loads(result.stdout)

        def states(report):
            return {f['name']: f['state'] for f in report['files']}

        def interrupt(binary):
            """Stop init with a real write error: no file can grow past 10 kB, so only actions.lua fits."""
            def cap():
                signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
                resource.setrlimit(resource.RLIMIT_FSIZE, (10000, resource.RLIM_INFINITY))
            result = subprocess.run([binary, 'init', '--json'], env=self.env, capture_output=True, timeout=15, preexec_fn=cap)
            self.assertEqual(1, result.returncode, result.stdout)
            plan = json.loads(journal.read_text())
            self.assertEqual(managed, [change['name'] for change in plan['changes']])
            # The write that stopped left its stage file. The journal names it exactly.
            stage = target / plan['stage']
            self.assertRegex(stage.name, r'\A\.stage-[0-9a-f]{32}\Z')
            self.assertEqual((10000, 0o600), (stage.stat().st_size, stage.stat().st_mode & 0o777))
            self.assertCountEqual([stage.name], set(os.listdir(target)) - set(managed) - {marker.name})
            return stage

        def snapshot():
            return {name: (target / name).read_bytes() for name in managed}

        def converged(report):
            self.assertEqual(('current', dict.fromkeys(managed, 'current')), (report['state'], states(report)))
            self.assertFalse(journal.exists())
            self.assertCountEqual(managed + [marker.name], os.listdir(target))
            self.assertEqual([dict(name=f['name'], sha256=hashlib.sha256((target / f['name']).read_bytes()).hexdigest()) for f in report['files']],
                             json.loads(marker.read_text()))

        # (a) A first install stops after the first file and before the marker.
        stage = interrupt(BINARY)
        self.assertCountEqual(['actions.lua', stage.name], os.listdir(target))
        partial = stage.read_bytes()
        preview = setup('--dry-run')
        self.assertEqual(('missing', 'current', 'missing'), (preview['state'], states(preview)['actions.lua'], states(preview)['bridge.lua']))
        self.assertTrue(journal.exists())
        self.assertEqual(partial, stage.read_bytes())
        converged(setup())
        first = snapshot()

        # (b) An upgrade stops after the first changed file and before the marker.
        receipt = marker.read_bytes()
        stage = interrupt(other)
        partial = stage.read_bytes()
        torn = snapshot()
        self.assertNotEqual(first['actions.lua'], torn['actions.lua'])
        self.assertEqual((first['cockpit_plugin.lua'], receipt), (torn['cockpit_plugin.lua'], marker.read_bytes()))
        for binary, expected in ((other, dict(zip(managed, ('current', 'current', 'outdated', 'current')))),
                                 (BINARY, dict(zip(managed, ('outdated', 'current', 'current', 'current'))))):
            preview = setup('--dry-run', binary=binary)
            self.assertEqual(('outdated', expected), (preview['state'], states(preview)))
        self.assertEqual((torn, partial), (snapshot(), stage.read_bytes()))
        converged(setup(binary=other))
        second = snapshot()
        self.assertNotEqual(first['cockpit_plugin.lua'], second['cockpit_plugin.lua'])
        converged(setup())
        self.assertEqual(first, snapshot())

        # (c) An edit by the user during the interruption stays, and both binaries refuse.
        stage = interrupt(other)
        partial = stage.read_bytes()
        pending = journal.read_bytes()
        core = target / 'cockpit_core.lua'
        core.write_text('edit')
        for binary in (BINARY, other):
            preview = setup('--dry-run', binary=binary)
            self.assertEqual(('modified', 'modified'), (preview['state'], states(preview)['cockpit_core.lua']))
            self.assertIn('refusing modified or foreign Rex files', setup(binary=binary, code=1)['message'])
            self.assertEqual(('edit', pending, receipt, partial), (core.read_text(), journal.read_bytes(), marker.read_bytes(), stage.read_bytes()))
        core.write_bytes(first['cockpit_core.lua'])

        # (d) With an intent pending, a foreign file and a symlink still block. The stage file that the journal names does not.
        foreign = target / 'notes'
        foreign.write_text('keep')
        self.assertEqual('conflict', setup('--dry-run')['state'])
        setup(code=1)
        self.assertEqual('keep', foreign.read_text())
        foreign.unlink()
        plugin = target / 'cockpit_plugin.lua'
        outside = self.root / 'outside.lua'
        outside.write_bytes(first['cockpit_plugin.lua'])
        plugin.unlink()
        plugin.symlink_to(outside)
        self.assertEqual('conflict', states(setup('--dry-run'))['cockpit_plugin.lua'])
        setup(binary=other, code=1)
        self.assertTrue(plugin.is_symlink())
        self.assertEqual((first['cockpit_plugin.lua'], pending), (outside.read_bytes(), journal.read_bytes()))
        plugin.unlink()
        plugin.write_bytes(first['cockpit_plugin.lua'])
        # The journal proves one exact name. A file that only looks like a temporary
        # file is foreign: Jeeves stops, and the file keeps every byte.
        before = snapshot()
        other_stage = '.stage-' + ('0' * 32 if stage.name != '.stage-' + '0' * 32 else '1' * 32)
        for name in ('0123456789abcdef', other_stage, stage.name + '.bak'):
            leftover = target / name
            leftover.write_text('not ours')
            made = os.lstat(leftover)
            for binary in (BINARY, other):
                self.assertEqual('conflict', setup('--dry-run', binary=binary)['state'])
                self.assertIn('refusing modified or foreign Rex files', setup(binary=binary, code=1)['message'])
            kept = os.lstat(leftover)
            self.assertEqual(('not ours', made.st_ino, made.st_mtime_ns), (leftover.read_text(), kept.st_ino, kept.st_mtime_ns))
            self.assertEqual((before, pending, partial, receipt), (snapshot(), journal.read_bytes(), stage.read_bytes(), marker.read_bytes()))
            leftover.unlink()
        # The proven name gives no authority over a symlink or a directory.
        for make, undo in ((lambda: stage.symlink_to(outside), stage.unlink), (stage.mkdir, stage.rmdir)):
            stage.unlink()
            make()
            self.assertEqual('conflict', setup('--dry-run')['state'])
            setup(binary=other, code=1)
            self.assertTrue(stage.is_symlink() or stage.is_dir())
            self.assertEqual((first['cockpit_plugin.lua'], pending), (outside.read_bytes(), journal.read_bytes()))
            undo()
            stage.write_bytes(partial)
        self.assertEqual('outdated', setup('--dry-run', binary=other)['state'])
        self.assertEqual(partial, stage.read_bytes())
        converged(setup(binary=other))
        self.assertEqual(second, snapshot())
        leftover = target / '0123456789abcdef'
        leftover.write_text('not ours')
        self.assertEqual('conflict', setup('--dry-run', binary=other)['state'])
        setup(binary=other, code=1)
        self.assertEqual('not ours', leftover.read_text())
        leftover.unlink()

        # An intent that Jeeves cannot read is an explicit stop, not a guess.
        changes = [dict(name=name, new='0' * 64) for name in managed]
        for make in (lambda: journal.write_text('[{"name":"actions.lua"'), lambda: journal.symlink_to(outside),
                     # A journal cannot name a managed file, a path or an arbitrary file as its stage file.
                     lambda: journal.write_text(json.dumps(changes)),
                     lambda: journal.write_text(json.dumps(dict(stage='actions.lua', changes=changes))),
                     lambda: journal.write_text(json.dumps(dict(stage='../rex/actions.lua', changes=changes))),
                     lambda: journal.write_text(json.dumps(dict(stage='0123456789abcdef', changes=changes)))):
            make()
            self.assertEqual('conflict', setup('--dry-run')['state'])
            self.assertIn('cannot finish the previous Rex file update', setup(code=1)['message'])
            self.assertEqual(second, snapshot())
            journal.unlink()
        converged(setup())

        # Two first installs at the same time serialize on rex.lock.
        shutil.rmtree(target)
        with ThreadPoolExecutor(4) as pool:
            reports = list(pool.map(lambda _: setup(), range(4)))
        for report in reports:
            converged(report)
        self.assertEqual(first, snapshot())

    @unittest.skipUnless(shutil.which('lua'), 'Lua is optional')
    def test_rex_offline(self):
        self.config['tools'] = {'rex': str(self.root / 'absent')}
        for script in ('rex_core.lua', 'rex_lab.lua', 'rex_ux.lua'):
            subprocess.run(['lua', f'tests/{script}'], cwd=ROOT, env=self.env, check=True, timeout=10)
        replay = subprocess.run(['lua', 'scripts/rex-lab/terminal.lua', '--stream'],
                                input='24 112 5\n24 112 j\n12 48 ?\n', text=True, capture_output=True,
                                cwd=ROOT, env=self.env, check=True, timeout=10)
        self.assertIn('Safe actions', replay.stdout)
        self.assertIn('2 / 6', replay.stdout)
        self.assertIn('Freeze', replay.stdout)
        self.config['state_dir'] = str(self.root / 'state "x"\\1')
        self.save_config()
        setup = json.loads(self.run_cli('init', '--json'))
        if rex := shutil.which('rex'):
            init = self.root / '.config/rex/init.lua'
            with init.open('a') as config:
                config.write('rex.bind("cmd+j>t", "jeeves_tasks_board")\n')
                config.write('rex.bind("ctrl+j>f", "jeeves_cockpit", {view_file=true})\n')
            report = json.loads(subprocess.check_output([rex, 'config', 'check', '--json', init], env=self.env, timeout=10))
            self.assertEqual(3, len(report['actions']))
            self.assertEqual(2, report['bindings'])
            self.assertFalse(report.get('warnings'))
        subprocess.run([shutil.which('lua'), 'tests/rex_actions.lua', setup['include'], setup['wrapper'], BINARY, str(self.home)],
                       cwd=ROOT, env=dict(self.env, PATH='/usr/bin:/bin'), check=True, timeout=10)

    @unittest.skipUnless(shutil.which('rex') and shutil.which('lua'), 'The private Rex lab needs rex and lua')
    def test_rex_private_lab_entry_tab(self):
        """The real cockpit on a private Rex server: one entry in its tab, then r, a reply and Enter."""
        fake = [sys.executable, 'scripts/rex-lab/fake_jeeves.py']
        # A Unix socket path has a short limit, so the server gets a short directory of its own.
        short = tempfile.mkdtemp(prefix='jl-', dir='/tmp')
        self.addCleanup(shutil.rmtree, short, ignore_errors=True)
        # self.env puts a fake rex first on PATH. The lab needs the real one, away from any real home or session.
        env = {k: v for k, v in os.environ.items() if not k.startswith(('JEEVES_', 'REX_'))}
        env.update(TMPDIR=short, HOME=short)
        def one(project, kind):
            rows = json.loads(subprocess.run([*fake, 'unread', project, '--decisions'], cwd=ROOT, capture_output=True,
                                             check=True, timeout=10).stdout)['entries']
            ident = hashlib.sha256(f'{project}-{kind}-1'.encode()).hexdigest()
            found = json.loads(subprocess.run([*fake, 'unread', '--entry', ident], cwd=ROOT, capture_output=True,
                                              check=True, timeout=10).stdout)['entries']
            self.assertEqual([(project, kind, ident)], [(e['project'], e['kind'], e['id']) for e in found])
            self.assertTrue(all(len(e['id']) == 64 for e in rows))
            return ident
        def shot(project, kind, ident, keys=''):
            label = 'Jeeves: %s · %s %s' % (project, 'decision' if kind == 'decisions' else 'progress', ident[:8])
            launch = dict(command='unread', project=project, decisions=True, entry=ident, target=label)
            done = subprocess.run([sys.executable, 'scripts/rex-lab/live.py', 'shot', '--view', 'reports', '--size', '120x16',
                                   '--summary', '--settle', '2', '--keys', keys, '--launch', json.dumps(launch)],
                                  cwd=ROOT, env=env, capture_output=True, text=True, timeout=90)
            self.assertEqual(0, done.returncode, done.stderr)
            frame, summary = done.stdout.rstrip('\n').rsplit('\n', 1)
            return frame, json.loads(summary), label
        update = one('harbor', 'progress')
        frame, summary, label = shot('harbor', 'progress', update)
        self.assertEqual((1, update, label, False), tuple(summary.get(k) for k in ('count', 'selected_id', 'target', 'stale')))
        for text in ('One progress update', 'Shipped the first cut', 'The new path is behind a flag.', 'r reply (Enter sends)'):
            self.assertIn(text, frame)
        self.assertNotIn('Measured the baseline', frame)
        choice = one('lumen', 'decisions')
        frame, summary, label = shot('lumen', 'decisions', choice)
        self.assertIn('One decision', frame)
        self.assertIn('Keep one config file', frame)
        self.assertEqual((1, choice, label), (summary['count'], summary['selected_id'], summary['target']))
        # r, the text and Enter: the reply is saved, the entry leaves Unread, and the tab confirms it.
        frame, summary, label = shot('lumen', 'decisions', choice, 'r o k <enter>')
        self.assertIn('Reply saved and marked read. Manager review pending.', frame)
        self.assertNotIn('notified', frame)
        self.assertIn('Reply saved and marked read. Press q to close this tab.', frame)
        for text in ('STALE', 'Entry missing', 'Selection disappeared', 'Keep one config file'):
            self.assertNotIn(text, frame)
        self.assertEqual((0, label, False), (summary['count'], summary['target'], summary['stale']))
        # x marks the entry read without a reply. The tab says that the entry is read.
        frame, summary, label = shot('harbor', 'progress', update, 'x')
        self.assertIn('This entry is read or changed. Press q to close this tab.', frame)
        self.assertEqual((0, label), (summary['count'], summary['target']))

    @unittest.skipUnless(shutil.which('rex') and shutil.which('lua'), 'The private Rex lab needs rex and lua')
    def test_rex_private_lab_kanban_board(self):
        """The real cockpit on a private Rex server: a wide Work pane is the Kanban board, and Left and Right change lanes."""
        short = tempfile.mkdtemp(prefix='jl-', dir='/tmp')
        self.addCleanup(shutil.rmtree, short, ignore_errors=True)
        env = {k: v for k, v in os.environ.items() if not k.startswith(('JEEVES_', 'REX_'))}
        env.update(TMPDIR=short, HOME=short)
        def shot(keys='', size='150x34'):
            done = subprocess.run([sys.executable, 'scripts/rex-lab/live.py', 'shot', '--view', 'work', '--size', size,
                                   '--summary', '--settle', '1', '--keys', keys],
                                  cwd=ROOT, env=env, capture_output=True, text=True, timeout=90)
            self.assertEqual(0, done.returncode, done.stderr)
            frame, summary = done.stdout.rstrip('\n').rsplit('\n', 1)
            return re.sub(r'\x1b\[[0-9;:]*m', '', frame), json.loads(summary)['selected_id']
        # The lab changes the middle lanes every ten seconds. The first lane and the last lane stay.
        first, last = {'lab-101', 'lab-102', 'lab-1010'}, {'lab-140', 'lab-141'}
        frame, selected = shot()
        for text in (' NEEDS YOU 3 ', ' QUEUE 2 ', ' DETAILS ', 'z auto', 'h/l lane', 'Tab detail'):
            self.assertIn(text, frame)
        self.assertNotIn(' WORK ─', frame)
        self.assertEqual('lab-101', selected)
        # One Right selects a card in another lane. The focus stays on the board.
        frame, selected = shot('<right>')
        self.assertNotIn(selected, first)
        self.assertIn('Tab detail', frame)
        self.assertNotIn('Tab board', frame)
        # More presses than lanes stop at the last lane, then at the first one. The row in the lane stays.
        self.assertEqual('lab-140', shot('<right> ' * 6)[1])
        self.assertEqual('lab-141', shot('<right> ' * 6 + '<down> <right>')[1])
        self.assertIn(shot('<right> ' * 6 + '<left> ' * 6)[1], first)
        # Tab moves focus to the details and back. Left in the details returns to the board.
        frame, selected = shot('<right> <tab>')
        self.assertIn('Tab board', frame)
        self.assertNotIn(selected, first)
        frame, selected = shot('<tab> <shift+tab> <tab> <left>')
        self.assertIn('Tab detail', frame)
        self.assertEqual('lab-101', selected)
        # z shows the list beside the details, then above them, then the board again.
        frame, selected = shot('z <right>')
        for text in ('z side', '┬ DETAILS ', 'Tab list'):
            self.assertIn(text, frame)
        self.assertEqual('lab-101', selected)
        frame, _ = shot('z z')
        self.assertIn('z stacked', frame)
        self.assertNotIn('┬', frame)
        self.assertNotIn('h/l lane', frame)
        frame, selected = shot('z z z <right>')
        for text in ('z auto', ' NEEDS YOU 3 ', 'h/l lane'):
            self.assertIn(text, frame)
        self.assertNotIn(selected, first)
        # A pane below 120 columns keeps the list, above the details. Right moves focus to the details there.
        frame, selected = shot('<right>', '110x34')
        self.assertIn(' WORK ─', frame)
        self.assertIn('Tab list', frame)
        self.assertNotIn('┬', frame)
        self.assertEqual('lab-101', selected)

    @unittest.skipUnless(shutil.which('rex') and shutil.which('lua'), 'The private Rex lab needs rex and lua')
    def test_rex_private_lab_details_copy_and_scroll(self):
        """The real cockpit on a private Rex server: n and p scroll the details, and C copies from them."""
        short = tempfile.mkdtemp(prefix='jl-', dir='/tmp')
        self.addCleanup(shutil.rmtree, short, ignore_errors=True)
        env = {k: v for k, v in os.environ.items() if not k.startswith(('JEEVES_', 'REX_'))}
        env.update(TMPDIR=short, HOME=short)
        decision = json.dumps(dict(command='tasks', task='lab-101', target='Jeeves: Tasks · lab-101'))
        def shot(keys='', view='work', launch='{}', size='100x14'):
            done = subprocess.run([sys.executable, 'scripts/rex-lab/live.py', 'shot', '--view', view, '--size', size,
                                   '--clipboard', '--settle', '1', '--keys', keys, '--launch', launch],
                                  cwd=ROOT, env=env, capture_output=True, text=True, timeout=90)
            self.assertEqual(0, done.returncode, done.stderr)
            frame, probe = done.stdout.rstrip('\n').rsplit('\n', 1)
            return re.sub(r'\x1b\[[0-9;:]*m', '', frame), json.loads(probe)
        # A decision board has one row. The list cannot move, so n and p scroll the details below it.
        frame, probe = shot(launch=decision)
        for text in ('Decide the retry budget', ' DETAILS ', ' C copy ', 'NEEDS YOU  lab-101', 'Tab detail', 'C copy'):
            self.assertIn(text, frame)
        self.assertNotIn('Option B', frame)
        self.assertNotIn('n/p scroll', frame)
        # The block asks Rex for no mouse events, so a drag stays a text selection of the app. Nothing is copied yet.
        self.assertEqual({'clipboard': None, 'mouse_tracking': False}, probe)
        for down in ('n n n', 'j j j', '<down> <down> <down>'):
            frame, _ = shot(down, launch=decision)
            self.assertIn('Option B', frame, down)
            self.assertNotIn('NEEDS YOU  lab-101', frame, down)
            self.assertIn('Tab detail', frame, down)
        frame, _ = shot('n n n p p p', launch=decision)
        self.assertIn('NEEDS YOU  lab-101', frame)
        self.assertNotIn('Option B', frame)
        # In the details pane the same keys scroll, and the pane title names them.
        frame, _ = shot('<tab> n n n', launch=decision)
        for text in ('Option B', ' n/p scroll  C copy ', 'Tab list'):
            self.assertIn(text, frame)
        frame, _ = shot('<tab> n n n p p p', launch=decision)
        self.assertNotIn('Option B', frame)
        # C lists what the entry holds. Nothing is copied until a choice.
        frame, probe = shot('C', launch=decision)
        for text in ('╭─ Copy ', 'Copy 1/4  Enter or 1-9 copy  C all details  Esc cancel',
                     '> 1 link: https://example.com/retry-budget', '  2 ID: lab-101', '  3 path: ', '  4 details: # Decide'):
            self.assertIn(text, frame)
        self.assertIsNone(probe['clipboard'])
        for keys, notice, held in (('C <enter>', 'Copied link to clipboard.', 'https://example.com/retry-budget'),
                                   ('C 2', 'Copied ID to clipboard.', 'lab-101'),
                                   ('C n n p <enter>', 'Copied ID to clipboard.', 'lab-101'),
                                   ('<tab> n C 2', 'Copied ID to clipboard.', 'lab-101')):
            frame, probe = shot(keys, launch=decision)
            self.assertIn(notice, frame, keys)
            self.assertNotIn('╭─ Copy ', frame, keys)
            self.assertEqual(held, probe['clipboard'], keys)
        frame, probe = shot('C C', launch=decision)
        self.assertIn('Copied details to clipboard.', frame)
        for text in ('# Decide the retry budget', '- **Option B**: 10 retries with backoff, then alert.', 'https://example.com/retry-budget'):
            self.assertIn(text, probe['clipboard'])
        frame, probe = shot('C <esc>', launch=decision)
        self.assertNotIn('Copied', frame)
        self.assertIsNone(probe['clipboard'])
        # Every board opens with the list above full-width details, also on a wide pane, and tracks no mouse.
        # A drag over the details then selects no list text. z puts the two side by side, and z again returns.
        for view, keys in (('reports', ''), ('reports', 'D'), ('local-changes', ''), ('housekeeping', ''), ('work', '')):
            frame, probe = shot(keys, view=view, size='200x20')
            rows = frame.split('\n')
            title = next(n for n, row in enumerate(rows) if row.startswith(' DETAILS ─'))
            self.assertTrue(any(row.startswith((' LIST ─', ' WORK ─')) for row in rows[:title]), view)
            for text in ('┬', '│ '):
                self.assertNotIn(text, '\n'.join(rows[title:]), view)
            self.assertIn('z auto', frame, view)
            self.assertFalse(probe['mouse_tracking'], view)
        for view in ('reports', 'local-changes', 'housekeeping'):
            frame, _ = shot('z', view=view, size='200x20')
            for text in ('z side', '┬ DETAILS '):
                self.assertIn(text, frame, view)
            frame, _ = shot('z z', view=view, size='200x20')
            self.assertIn('z auto', frame, view)
            self.assertNotIn('┬', frame, view)
        # Each board copies the fields of its row. Local Changes offers the push command first.
        frame, probe = shot('C', view='local-changes', size='130x16')
        self.assertIn('> 1 path: ', frame)
        frame, probe = shot('j C', view='local-changes', size='130x16')
        self.assertIn('> 1 command: jj bookmark set main', frame)
        self.assertNotIn('CHECKED', frame.split('╭─ Copy ')[1])
        frame, probe = shot('j C 1', view='local-changes', size='130x16')
        self.assertIn('Copied command to clipboard.', frame)
        # The copy runs as pasted, so it holds no placeholder for the checked operation.
        self.assertRegex(probe['clipboard'], r'^jj bookmark set main -r \w+ && jj git push --remote origin --bookmark main$')
        frame, probe = shot('C 1', view='housekeeping', size='130x16')
        self.assertIn('Copied ID to clipboard.', frame)
        self.assertTrue(probe['clipboard'])
        frame, probe = shot('C', view='reports', size='130x16')
        self.assertIn('Copied details to clipboard.', frame)
        self.assertIn('Atlas search', probe['clipboard'])
        frame, probe = shot('D C C', view='reports', size='130x16')
        self.assertIn('Copied details to clipboard.', frame)
        self.assertIn('Shipped the first cut', probe['clipboard'])

    @unittest.skipUnless(shutil.which('rex') and shutil.which('lua'), 'The private Rex lab needs rex and lua')
    def test_rex_private_lab_stop_workers(self):
        """The real cockpit on a private Rex server: S stops the worker of a row, or the workers of the marked rows."""
        short = tempfile.mkdtemp(prefix='jl-', dir='/tmp')
        self.addCleanup(shutil.rmtree, short, ignore_errors=True)
        env = {k: v for k, v in os.environ.items() if not k.startswith(('JEEVES_', 'REX_'))}
        env.update(TMPDIR=short, HOME=short)
        def shot(keys):
            done = subprocess.run([sys.executable, 'scripts/rex-lab/live.py', 'shot', '--view', 'work', '--size', '150x34',
                                   '--settle', '1', '--keys', keys],
                                  cwd=ROOT, env=env, capture_output=True, text=True, timeout=90)
            self.assertEqual(0, done.returncode, done.stderr)
            return re.sub(r'\x1b\[[0-9;:]*m', '', done.stdout)
        # The sheet names the worker, its task and its state before anything stops.
        frame = shot('S')
        for text in ('Stop worker pi-atlas-import and close its tab? [y/N]', '1 worker selected: worker · task · status',
                     'pi-atlas-import · lab-101 · needs you', 'Each task stays open. Press x afterwards to close it.'):
            self.assertIn(text, frame)
        # Any key but y cancels. The worker stays on its card.
        frame = shot('S <wait:1> n')
        self.assertIn('⚙ pi-atlas-import', frame)
        self.assertNotIn('Stopped', frame)
        frame = shot('S <wait:1> y <wait:3>')
        self.assertIn('Stopped pi-atlas-import. Press x to close lab-101.', frame)
        self.assertNotIn('⚙ pi-atlas-import', frame)
        # Marked rows: the sheet counts the rows with no worker and refuses a worker on another host.
        frame = shot('* a S')
        self.assertRegex(frame, r'Stop [45] workers and close their tabs\? \[y/N\]')
        self.assertRegex(frame, r'[45] workers selected \([56] rows have no worker\)')
        for text in ('pi-atlas-search · lab-110 · working', 'claude-harbor-tides · lab-111 · working', 'pi-atlas-upload · lab-130 · ',
                     ': not on this Rex host'):
            self.assertIn(text, frame)
        self.assertRegex(frame, r'Skipped pi-lumen-preview · lab-112 · \w+: not on this Rex host')
        # One worker refuses. The others stop, the reason stays on the board, and the marks stay for x.
        frame = shot('* a S <wait:1> y <wait:4>')
        self.assertRegex(frame, r'Stopped [34] of [45] workers: pi-atlas-upload: worker foreground changed; refusing signal')
        self.assertIn('11 marked', frame)
        for name in ('pi-atlas-search', 'claude-harbor-tides', 'pi-atlas-import'):
            self.assertNotIn('⚙ ' + name, frame)
        frame = shot('* a S <wait:1> y <wait:4> x')
        self.assertIn('close tasks: 11', frame)
        self.assertIn('lab-130 · atlas · Flaky upload test on slow disks · live worker: x skips this task, S stops the worker', frame)
        self.assertNotIn('lab-110 · atlas · Search index rebuild after schema change · live', frame)

    def test_installed_skills_are_neutral_and_preserve_edits(self):
        target = self.root / "skills"
        self.run_cli("skill", "setup", "--target", str(target))
        path = target / "tell-jeeves" / "SKILL.md"
        shown = self.run_cli("skill", "show", "tell-jeeves")
        self.assertIn(b"jeeves skill show tell-jeeves", path.read_bytes())
        self.assertLess(path.stat().st_size, len(shown))
        self.assertIn(b"--home HOME", shown)
        self.run_cli("skill", "setup", "--target", str(target))
        path.write_text("operator edit")
        self.run_cli("skill", "setup", "--target", str(target), code=1)
        self.assertEqual("operator edit", path.read_text())

    def test_user_skill_lifecycle_and_legacy_cleanup(self):
        env = dict(self.env, PATH="", JEEVES_HOME=str(self.root / "no-instance"))
        def skill(*args, **kwargs):
            return self.run_cli("skill", *args, env=env, **kwargs).decode()

        for command in ("setup", "status", "remove", "show"):
            self.assertIn(command, skill("--help"))
        shared = self.root / ".agents/skills/tell-jeeves"
        claude = self.root / ".claude/skills/tell-jeeves"
        legacy = self.root / ".pi/agent/skills/tell-jeeves"
        self.assertIn(f"missing: {shared}", skill("status"))
        self.assertFalse(shared.parent.parent.exists())
        installed = skill("setup")
        for directory in (shared, claude):
            self.assertFalse(directory.is_symlink())
            self.assertIn(str(directory / "SKILL.md"), installed)
        self.assertFalse((shared / "SKILL.md").samefile(claude / "SKILL.md"))
        self.assertIn(f"installed: {claude}", skill("status"))
        self.assertEqual("", skill("setup"))
        legacy.parent.mkdir(parents=True)
        shared.rename(legacy)
        unrelated = legacy.parent / "housekeeping"
        unrelated.mkdir()
        (unrelated / "SKILL.md").write_text("not managed")
        self.assertIn(f"legacy installed: {legacy}", skill("status"))
        result = skill("setup")
        self.assertIn(f"removed: {legacy}", result)
        self.assertIn(f"legacy unmanaged: {unrelated}", result)
        self.assertFalse(legacy.exists())
        shared.rename(legacy)
        self.assertIn(f"removed: {legacy}", skill("remove"))
        self.assertFalse(claude.exists())
        self.assertFalse(legacy.exists())
        self.assertEqual("not managed", (unrelated / "SKILL.md").read_text())

    def test_pi_extension_ownership(self):
        entry = self.root / ".pi/agent/extensions/jeeves-pi/index.ts"
        self.run_cli("skill", "setup")
        self.assertEqual(self.run_cli("skill", "show", "jeeves-pi"), entry.read_bytes())
        self.assertIn(f"installed: {entry.parent}".encode(), self.run_cli("skill", "status"))
        self.run_cli("skill", "remove")
        self.assertFalse(entry.parent.exists())
        self.run_cli("skill", "setup")
        entry.write_text("// operator-owned\n")
        for action, code in (("status", 0), ("setup", 1), ("remove", 1)):
            self.assertIn(f"unmanaged: {entry.parent}".encode(), self.run_cli("skill", action, code=code))
            self.assertEqual("// operator-owned\n", entry.read_text())

    def test_project_skill_links_and_ownership(self):
        project = self.root / "project"
        project.mkdir()
        def skill(action, **kwargs):
            return self.run_cli("skill", action, "--project", cwd=project, **kwargs)

        skill("setup")
        directory = project / ".agents/skills/tell-jeeves"
        link = project / ".claude/skills/tell-jeeves"
        self.assertFalse(link.readlink().is_absolute())
        self.assertEqual(directory, link.resolve())
        self.assertIn(str(link).encode(), skill("remove"))
        self.assertFalse(link.is_symlink())
        self.assertFalse(directory.exists())
        skill("setup")
        (directory / "notes").write_text("mine")
        self.assertIn(f"unmanaged: {directory}".encode(), skill("status"))
        skill("remove", code=1)
        self.assertEqual("mine", (directory / "notes").read_text())
        (directory / "notes").unlink()
        link.unlink()
        link.symlink_to(self.root)
        skill("setup", code=1)
        skill("remove", code=1)
        self.assertEqual(self.root, link.readlink())

    def test_drop_files_inbox_label_words_project_and_event_only(self):
        self.config["operator"] = {"name": "Synthetic Operator"}
        self.save_config()
        result = json.loads(self.run_cli("intake", "--drop", "--title", "Drop synthetic",
                                         "--brief", "-", "--words", "stop tracking synthetic",
                                         "--project", str(self.root), input=b"Retain the repository.\n"))
        self.assertTrue(result["drop"])
        self.assertEqual(str(self.root), result["project"])
        created = json.loads((self.home / "created.json").read_text())
        self.assertEqual("jeeves:inbox,jeeves:drop", created[created.index("--labels") + 1])
        description = created[created.index("--description") + 1]
        self.assertIn("Retain the repository.\n", description)
        self.assertIn("drop protocol", description)
        self.assertIn("Synthetic Operator's words: stop tracking synthetic", description)
        self.assertNotIn("jeeves:ready", description)
        self.assertEqual({"events.jsonl"}, {p.name for p in self.state.iterdir()})
        self.assertEqual({"event": "inbox", "id": "fixture.1", "drop": True, "title": "Drop synthetic"},
                         json.loads(self.run_cli("events")))

    def test_drop_validation_refuses_without_filing(self):
        self.config["operator"] = {"name": "Synthetic Operator"}
        self.save_config()
        base = ("intake", "--title", "Drop synthetic", "--brief", "Stop tracking only.")
        cases = [
            (base + ("--track",), b"unknown flag --track"),
            (base + ("--drive",), b"unknown flag --drive"),
            (base + ("--mode", "drop"), b"unknown flag --mode"),
            (base + ("--drop=wrong",), b"invalid boolean value"),
            (base + ("--drop", "--project", str(self.root), "--no-project"), b"mutually exclusive"),
            (("intake", "--drop", "--title", "", "--brief", "Stop"), b"a title and a non-empty brief"),
            (("intake", "--drop", "--title", "Drop", "--brief", "\u2003"), b"a title and a non-empty brief"),
        ]
        for args, error in cases:
            with self.subTest(args=args):
                result = subprocess.run([BINARY, *args], env=self.env, capture_output=True, timeout=15)
                self.assertEqual(2, result.returncode)
                self.assertEqual(b"", result.stdout)
                self.assertIn(error, result.stderr)
                self.assertFalse((self.home / "created.json").exists())
                self.assertFalse((self.state / "events.jsonl").exists())
        result = subprocess.run([BINARY, "intake", "--help"], env=self.env, capture_output=True, timeout=15)
        self.assertIn(b"--drop", result.stdout)
        for flag in (b"--track", b"--drive", b"--mode"):
            self.assertNotIn(flag, result.stdout)

    def test_remote_drop_passes_structured_request_and_receiver_files_it(self):
        ssh = self.root / "fake-ssh"
        envelope = self.root / "envelope.json"
        ssh.write_text('#!/usr/bin/env python3\nimport pathlib, sys\n'
                       f'pathlib.Path({str(envelope)!r}).write_bytes(sys.stdin.buffer.read())\n')
        ssh.chmod(0o700)
        env = dict(self.env, JEEVES_HOST="synthetic.invalid", JEEVES_REMOTE_BIN="/synthetic/jeeves",
                   JEEVES_HOME="/synthetic/home", JEEVES_SSH=str(ssh))
        self.run_cli("intake", "--drop", "--title", "Drop remote", "--brief", "-",
                     "--words", "drop remote", "--no-project", input=b"Stop tracking remote.", env=env)
        request = json.loads(envelope.read_bytes())["request"]
        self.assertTrue(request["drop"])
        self.assertTrue({"track", "drive"}.isdisjoint(request))
        self.assertEqual("Stop tracking remote.", request["brief"])
        self.assertFalse((self.home / "created.json").exists())
        self.config["operator"] = {"name": "Synthetic Operator"}
        self.save_config()
        legacy = json.loads(envelope.read_bytes())
        legacy["request"].update(track=True, drop=False)
        self.run_cli("intake", "--request-stdin", input=json.dumps(legacy).encode(), code=1)
        self.assertFalse((self.home / "created.json").exists())
        result = json.loads(self.run_cli("intake", "--request-stdin", input=envelope.read_bytes()))
        self.assertTrue(result["drop"])
        self.assertIsNone(result["project"])
        created = json.loads((self.home / "created.json").read_text())
        self.assertEqual("jeeves:inbox,jeeves:drop", created[created.index("--labels") + 1])
        self.assertTrue(json.loads(self.run_cli("events"))["drop"])

    def test_editor_files_only_inbox_and_cleans_successful_draft(self):
        self.config["operator"] = {"name": "Synthetic Operator"}
        self.save_config()
        editor = self.root / "editor"
        record = self.root / "draft-path"
        editor.write_text('#!/usr/bin/env python3\nimport pathlib, sys\n'
                          'assert "drop: " + sys.argv[3] + "\\n" in pathlib.Path(sys.argv[4]).read_text()\n'
                          'pathlib.Path(sys.argv[4]).write_text(sys.argv[1])\n'
                          'pathlib.Path(sys.argv[2]).write_text(sys.argv[4])\n')
        editor.chmod(0o700)
        for prefill, drop, authority in (("no", True, "drop protocol"),
                                         ("yes", False, "Triage only")):
            with self.subTest(prefill=prefill):
                choice = "yes" if drop else "no"
                body = f'drop: {choice}\ntitle: \u2003Later\u00a0\nproject:\nbrief: \u3000Outcome: save only.\n'
                # Unicode whitespace and quoted multiline argv are not shell scripts.
                env = dict(self.env, VISUAL=f"'{editor}'\u2003'{body}' '{record}' '{prefill}'")
                args = ["--drop"] if prefill == "yes" else []
                result = json.loads(self.run_cli("intake", *args, env=env))
                self.assertEqual("fixture.1", result["id"])
                self.assertIsNone(result["project"])
                self.assertFalse(Path(record.read_text()).exists())
                created = json.loads((self.home / "created.json").read_text())
                labels = "jeeves:inbox,jeeves:drop" if drop else "jeeves:inbox"
                self.assertEqual(labels, created[created.index("--labels") + 1])
                description = created[created.index("--description") + 1]
                self.assertIn("Outcome: save only.", description)
                self.assertIn(authority, description)
                event = json.loads(self.run_cli("events"))
                self.assertEqual({"event": "inbox", "id": "fixture.1", "drop": drop, "title": "Later"}, event)

    def test_home_selection_config_and_environment(self):
        self.seed(ready=[issue("demo.1")])
        expected = json.loads(self.run_cli("tasks", "--json"))
        bad = dict(self.env, JEEVES_HOME="/invalid")
        self.assertEqual(expected, json.loads(self.run_cli("--home=" + str(self.home), "tasks", "--json", env=bad)))
        discover = dict(self.env)
        del discover["JEEVES_HOME"]
        self.assertEqual(expected, json.loads(self.run_cli("tasks", "--json", env=discover, cwd=self.home / "config")))
        for state in [".", "not-created", str(self.home / "another")]:
            self.config["state_dir"] = state
            self.save_config()
            self.run_cli("tasks", "--json", code=1)
        for value in [None, [], {"state_dir": str(self.state), "remote": {}}, {"state_dir": str(self.state), "watch": {"interval_seconds": -1}}]:
            (self.home / "config/jeeves.json").write_text(json.dumps(value))
            self.run_cli("tasks", "--json", code=1)
        self.config["state_dir"] = "../state"
        self.config.update(identity=None, tools={"br": None})
        self.save_config()
        self.assertEqual(expected, json.loads(self.run_cli("tasks", "--json")))
        self.assertEqual([], list(self.state.iterdir()), "read-only query created state")

    def test_tasks_json_scoping(self):
        ready = issue("demo.1", labels=["jeeves:ready"])
        inbox = issue("demo.2")
        active = dict(issue("demo.4"), assignee="jeeves")
        owned = issue("owned.1")
        nested = issue("owned.2.1")
        self.seed(ready=[ready, owned, nested], active=[active], inbox=[inbox],
                  epics=[issue("owned", labels=["jeeves:deputy:other"]), issue("owned.2", labels=["jeeves:deputy:inner"])])
        expected = dict(status="ok", workers=[], ready=[ready], active=[active], inbox=[inbox])
        actual = self.run_cli("tasks", "--json")
        self.assertEqual(expected, json.loads(actual))
        deputy = dict(self.env, JEEVES_DEPUTY="inner")
        actual = self.run_cli("tasks", "--home", str(self.home), "--json=true", env=deputy)
        self.assertEqual(dict(status="ok", workers=[], ready=[nested], active=[], inbox=[]), json.loads(actual))

    def test_help_colors(self):
        env = dict(self.env, TERM="xterm", NO_COLOR="")
        plain = self.run_cli("--help", env=env)
        self.assertEqual(plain, self.run_cli(env=env))
        self.assertNotIn(b"\x1b[", plain)
        forced = self.run_cli("--color", "always", "--help", env=dict(env, NO_COLOR="1", TERM="dumb"))
        self.assertIn(b"\x1b[1mDaily commands:\x1b[0m", forced)
        self.assertIn(b"\x1b[36mprojects, tasks, unread\x1b[0m", forced)
        self.assertIn(b"\x1b[36m--color WHEN\x1b[0m", forced)
        self.assertEqual(plain, re.sub(rb"\x1b\[\d+m", b"", forced))
        for args, expected in [(("help", "agent"), b"\x1b[36mworker"),
                               (("help", "remote"), b"\x1b[36mJEEVES_HOST"),
                               (("worker", "--help"), b"\x1b[36m--name\x1b[0m")]:
            self.assertIn(expected, self.run_cli(*args, "--color=always"))
        error = subprocess.run([BINARY, "--color=always", "tasks", "--bad"], env=env,
                               capture_output=True, timeout=10)
        self.assertEqual(2, error.returncode)
        self.assertIn(b"\x1b[31mjeeves:\x1b[0m", error.stderr)
        self.assertIn(b"\x1b[1mUsage:\x1b[0m", error.stderr)
        self.run_cli("--color", "sometimes", code=2)
        self.run_cli("--color", code=2)
        for flags, overrides, enabled in [((), {}, True), ((), {"NO_COLOR": "1"}, False),
                                          ((), {"TERM": "dumb"}, False), (("--color=never",), {}, False)]:
            with self.subTest(flags=flags, overrides=overrides):
                output = self.terminal_output(*flags, "--help", env=dict(env, **overrides))
                expected = forced if enabled else plain
                self.assertEqual(expected.replace(b"\n", b"\r\n"), output)

    def test_color_machine_and_human_views(self):
        self.housekeeping_fixture()
        for args in (("status",), ("worker", "list"), ("projects",), ("unread",), ("tasks",),
                     ("init", "--dry-run"), ("housekeeping",), ("local-changes",)):
            with self.subTest(args=args):
                prefix = ("--home", str(self.home), "--color", "always", *args)
                machine = self.run_cli(*prefix, "--json")
                self.assertNotIn(b"\x1b[", machine)
                json.loads(machine)
                flags = () if args[0] in ("worker", "init") else ("--plain",)
                self.assertIn(b"\x1b[", self.run_cli(*prefix, *flags))
        error = self.run_cli("--color=always", "tasks", "--bad", "--json", code=2)
        self.assertEqual("usage_error", json.loads(error)["status"])
        self.assertNotIn(b"\x1b[", error)

    def test_human_tasks(self):
        empty = b"\nReady\n  (none)\n\nActive\n  (none)\n\nInbox\n  (none)\n"
        self.assertEqual(empty, self.run_cli("tasks"))
        self.seed(ready=[dict(issue("demo.1", labels=["long-label-for-wrap", "second"]), title="hello\n\u001bworld 界👩‍💻 é")],
                  all_active=[dict(issue("owned.1"), assignee="different")],
                  epics=[issue("owned", labels=["jeeves:deputy:other"])],
                  details={"demo.1": {"id": "demo.1", "parent": "epic"}, "epic": {"id": "epic", "issue_type": "epic", "description": "Project: /src/org/project/project.root"},
                           "owned.1": {"id": "owned.1", "description": "Project: /some/other-project"}})
        for width in (100, 40, 200, 32, 11):
            if width == 11:
                self.run_cli("tasks", "--width", str(width), code=1)
                continue
            output = self.run_cli("tasks", "--width", str(width))
            colored = self.run_cli("--color", "always", "tasks", "--width", str(width))
            self.assertIn(b"\x1b[36mdemo.1\x1b[0m", colored)
            self.assertEqual(output, re.sub(rb"\x1b\[\d+m", b"", colored))
            self.assertNotIn(b"TASK", output)
            self.assertIn(b"other", output)
            self.assertNotIn(b"\x1b", output)
        output = self.terminal_output("tasks", env=dict(self.env, NO_COLOR="1"))
        self.assertEqual(self.run_cli("tasks", "--width", "40").replace(b"\n", b"\r\n"), output)

    def terminal_output(self, *args, env):
        master, slave = os.openpty()
        try:
            fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 40, 0, 0))
            process = subprocess.Popen([BINARY, *args], env=env, stdout=slave, stderr=subprocess.PIPE)
            self.addCleanup(lambda: process.poll() is None and process.kill())
            os.close(slave)
            slave = None
            output = b""
            while True:
                readable, _, _ = select.select([master], [], [], 15)
                self.assertTrue(readable, "terminal output stalled")
                try:
                    chunk = os.read(master, 65536)
                except OSError:
                    break
                if not chunk:
                    break
                output += chunk
            self.assertEqual(0, process.wait(timeout=5), process.stderr.read())
            process.stderr.close()
            return output
        finally:
            os.close(master)
            if slave is not None:
                os.close(slave)
        scoped = json.loads(self.run_cli("tasks", "--json"))
        self.assertEqual([], scoped["active"], "human inventory leaked into dispatch JSON")

    def test_remote_json_uses_process_exit_before_reading_envelope(self):
        ssh = self.root / "ssh"
        env = dict(self.env, JEEVES_HOST="offline.invalid", JEEVES_REMOTE_BIN="/fixture/jeeves", JEEVES_SSH=str(ssh))
        ssh.write_text("#!/bin/sh\nprintf '%s\\n' '{\"status\":\"usage_error\",\"message\":\"bad width\"}'\nexit 2\n")
        ssh.chmod(0o755)
        result = subprocess.run([BINARY, "tasks", "--json"], env=env, capture_output=True, timeout=5)
        self.assertEqual((2, b""), (result.returncode, result.stderr))
        self.assertEqual([("status", "usage_error"), ("message", "bad width")], list(json.loads(result.stdout).items()))
        projection = '{ "api": 1, "watch_interval_seconds": 123 }\n\n'
        ssh.write_text(f"#!/bin/sh\nprintf '%s' '{projection}'\n")
        self.assertEqual(projection.encode(), self.run_cli("activity", "--json", env=env))
        ssh.write_text("#!/bin/sh\nprintf '%s' '{\"status\":\"error\",\"message\":\"not authoritative\"}'\n"
                       "echo 'connection lost' >&2\nexit 255\n")
        message = json.loads(self.run_cli("activity", "--json", env=env, code=1))["message"]
        for evidence in ("255", "connection lost", "no local fallback"):
            self.assertIn(evidence, message)
        self.assertFalse((self.state / "activity-cache-v1.json").exists())

    def test_option_values_and_json_failures(self):
        for args, flag in [(("tasks", "--width", "--json"), "width"),
                           (("worker", "launch", "--name", "--json"), "name"),
                           (("intake", "--title", "--json"), "title"),
                           (("spring-clean", "--section", "--json"), "section"),
                           (("session-learning", "extract", "--out", "--json"), "out")]:
            with self.subTest(args=args):
                result = subprocess.run(self.resolve_cmd(args), env=self.env, capture_output=True, timeout=5)
                self.assertEqual((2, b""), (result.returncode, result.stderr))
                self.assertEqual([("status", "usage_error"), ("message", f"flag --{flag} requires a value")],
                                 list(json.loads(result.stdout).items()))
        self.config["operator"] = {"name": "Synthetic Operator"}
        self.save_config()
        filed = json.loads(self.run_cli("intake", "--title=--json", "--brief=--help"))
        self.assertFalse(filed["drop"])
        self.assertEqual("--json", json.loads((self.home / "created.json").read_text())[1])

    def test_trailing_home_selects_instance(self):
        missing = str(self.root / "missing")
        for args in (("worker", "list"), ("intercom", "list"), ("watch", "--checks", "1"),
                     ("events",), ("prompt", "show", "worker-brief"), ("note", "sample"),
                     ("tasks",), ("deputy", "alpha", "epic")):
            for selector in (("--home", missing), ("--home=" + missing,)):
                with self.subTest(args=args, selector=selector):
                    p = subprocess.run([BINARY, *args, *selector], env=self.env,
                                       capture_output=True, timeout=5)
                    self.assertEqual(1, p.returncode)
                    self.assertIn(f"invalid Jeeves home: lstat {missing}".encode(), p.stderr)

    def test_remote_shell_words(self):
        ssh = self.root / "ssh"
        ssh.write_text("#!/bin/sh\nprintf '%s' \"$3\"\n")
        ssh.chmod(0o700)
        for shell, path in (("sh", "'/a b'\\''c'"), ("fish", "'/a b\\'c'")):
            env = dict(self.env, JEEVES_HOST="synthetic.invalid", JEEVES_REMOTE_BIN="/bin/fixture",
                       JEEVES_REMOTE_SHELL=shell, JEEVES_SSH=str(ssh))
            command = self.run_cli("events", "--home", "/a b'c", env=env).decode()
            self.assertIn(f" /bin/fixture --home {path} events", command)

    def test_command_help_needs_no_home(self):
        self.run_cli("--help")
        for command in ("tasks", "status", "start", "watch", "events", "intake", "new", "skill setup", "note", "unread", "projects", "restart", "watchdog", "init", "worker", "worker stop", "intercom list", "deputy", "release", "doctor", "update", "stop", "housekeeping", "local-changes", "prompt show", "version", "help"):
            args = ["--home", str(self.root / "missing"), *command.split(), "--help"]
            result = subprocess.run([BINARY, *args], env=dict(self.env, JEEVES_HOST="offline.invalid"), capture_output=True, timeout=5)
            self.assertEqual((0, b""), (result.returncode, result.stderr))
            self.assertIn(b"Usage: jeeves", result.stdout)
        env = dict(self.env, JEEVES_HOST="offline.invalid")
        self.assertEqual(self.run_cli("--version", env=env), self.run_cli("version", env=env))
        for args in (("tasks", "--unknown"), ("tasks", "--json=wrong"), ("tasks", "--width", "wrong"), ("events", "--poll"), ("watch", "--checks", "999999999999999999999999"), ("intake", "--unknown"), ("intake", "--drop=wrong"), ("intake", "--title"), ("new", "--project"), ("skill", "setup", "--unknown"), ("skill", "setup", "--target", "--project"), ("note", "--unknown"), ("note", "alpha", "--title"), ("unread", "--decisions=wrong"), ("projects-watch",), ("restart", "--finish-pid", "-1"), ("worker", "unknown"), ("worker", "launch", "--add-dir")):
            result = subprocess.run([BINARY, *args], env=self.env, capture_output=True, timeout=5)
            self.assertEqual(2, result.returncode)
        self.assertEqual(self.run_cli("tasks", "--json"), self.run_cli("tasks", "--json", "--"))

    def test_report_files_index_and_symlink_boundaries(self):
        baseline = None
        reports = self.home / "projects"
        reports.mkdir()
        index = reports / "INDEX.md"
        index.write_text("# Projects\n\n| Project | Unread | What's new |\n|---|---|---|\n")
        self.assertEqual(b"Nothing unread.\n", self.run_cli("unread"))
        self.run_cli("note", "alpha", "--title", "Alpha 界", "--whats-new", "Question", input="\u00a0NEEDS YOU: choose.\n\u2003Keep detail.\u3000".encode())
        self.run_cli("note", "alpha", "--decision", "--whats-new", "Decision", input=b"- **2001-01-01** Use the small option.")
        today = datetime.datetime.now().strftime("%Y-%m-%d")
        progress = (reports / "alpha/progress.md").read_text()
        self.assertIn(f"- **{today}** NEEDS YOU: choose.\n  Keep detail.", progress)
        self.assertIn("| Decision |", index.read_text())
        self.assertNotIn("Question", index.read_text())
        self.assertIn("[decisions](alpha/decisions.md) (1)", index.read_text())
        unread = self.run_cli("unread", "alpha", "--needs-you", "--decisions")
        self.assertIn(b"choose", unread)
        self.assertNotIn(b"small option", unread)
        snapshot = {str(p.relative_to(reports)): p.read_bytes() for p in reports.rglob("*.md")}
        outputs = (unread, self.run_cli("projects"), self.run_cli("unread", "--decisions"))
        if baseline is not None:
            self.assertEqual(baseline, (snapshot, outputs))
        baseline = snapshot, outputs
        for args, text in [(("alpha",), b"- **2001-01-01** "), (("../escape",), b"entry"), (("alpha", "--title", "bad|title"), b"entry")]:
            self.assertEqual(b"", self.run_cli("note", *args, input=text, code=2))
            self.assertEqual(snapshot, {str(p.relative_to(reports)): p.read_bytes() for p in reports.rglob("*.md")})
        # Ancestor symlinks must be refused even when the target is inside the home.
        outside = self.home / "other-reports"
        reports.rename(outside)
        reports.symlink_to(outside, target_is_directory=True)
        try:
            for args in [("note", "alpha"), ("projects",), ("unread",)]:
                result = subprocess.run([BINARY, *args], env=self.env, input=b"must not save", capture_output=True, timeout=5)
                self.assertEqual(1, result.returncode)
                self.assertIn(b"symlink", result.stderr)
            self.assertEqual(snapshot, {str(p.relative_to(outside)): p.read_bytes() for p in outside.rglob("*.md")})
        finally:
            reports.unlink()
            shutil.rmtree(outside)

    def test_projects_watch_git_rename_spaces_and_deputy_scope(self):
        reports = self.home / "projects"
        (reports / "alpha").mkdir(parents=True)
        path = reports / "alpha/reply with spaces.md"
        path.write_text("original")
        def git(*args):
            return subprocess.run(["git", "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", *args], cwd=self.home, env=self.env, capture_output=True, check=True).stdout
        git("init")
        git("add", "projects")
        git("commit", "-m", "test: committed reports")
        git("mv", "projects/alpha/reply with spaces.md", "projects/alpha/renamed reply.md")
        (reports / "alpha/research").mkdir()
        (reports / "alpha/research/ignored.md").write_text("not a reply")
        (self.state / "deputies/alpha").mkdir(parents=True)
        (self.state / "deputies/alpha/projects.json").write_text(json.dumps({"projects": ["alpha"]}))
        env = dict(self.env, JEEVES_DEPUTY="alpha")
        result = self.run_cli("events", "--wait", "--poll", "0.05", env=env)
        row, = map(json.loads, result.splitlines())
        self.assertGreater(row.pop("enqueued_at"), 0)
        self.assertEqual(row.pop("age_ms"), 0)
        self.assertEqual({"event": "projects-edit", "changed": ["R projects/alpha/renamed reply.md"]}, row)

    def test_errors_never_print_partial_results(self):
        for fixture in [dict(fail=True), dict(malformed=True),
                        dict(epics=[issue("epic", labels=["jeeves:deputy:other", "jeeves:deputy:conflict"])])]:
            self.seed(**fixture)
            failure = json.loads(self.run_cli("tasks", "--json", code=1))
            self.assertEqual("runtime_error", failure["status"])
        self.assertEqual(b"", self.run_cli("--home", "", "tasks", code=2))
        self.run_cli("tasks", code=1, env=dict(self.env, JEEVES_DEPUTY="INVALID"))
        for args in [("--unknown",), ("tasks", "extra"), ("--home",), ("events", "extra"), ("--version", "extra"), ("tasks", "--width", "-1"), ("events", "--poll", "NaN")]:
            self.assertEqual(b"", self.run_cli(*args, code=2))

    def test_events_restart_partial_completion_two_streams_and_shrink(self):
        stream = self.state / "events.jsonl"
        stream.write_bytes(b'{"event":"one"}\n{"event":')
        (self.state / "intercom").mkdir()
        (self.state / "intercom/inbox.jsonl").write_bytes(b'{"event":"message"}\n')
        self.assertEqual(b'{"event":"one"}\n{"event":"message"}\n', self.run_cli("events"))
        self.assertEqual(b"", self.run_cli("events"))
        with stream.open("ab") as f:
            f.write(b'"two"}\n')
        self.assertEqual(b'{"event":"two"}\n', self.run_cli("events"))
        cursor = self.state / "events-cursor.json"
        entry = json.loads(cursor.read_text())[str(stream)]
        self.assertEqual(len(stream.read_bytes()), entry["offset"])
        self.assertEqual(stream.stat().st_ino, entry["inode"])
        self.assertEqual(0o600, cursor.stat().st_mode & 0o777)
        # Same-size replacement with a new inode must reset the cursor and emit the new line.
        replacement = stream.with_suffix(".new")
        replacement.write_bytes(b" " * (len(stream.read_bytes()) - 3) + b"{}\n")
        os.replace(replacement, stream)
        self.assertIn(b'{}\n', self.run_cli("events"))
        stream.write_bytes(b'{}\n')
        self.assertEqual(b'{}\n', self.run_cli("events"))
        large = b'x' * (4 * 1024 * 1024 + 1) + b'\n'
        with stream.open("ab") as f:
            f.write(large)
        self.assertEqual(large, self.run_cli("events"))

    def test_wait_reports_queue_age_without_changing_the_spool(self):
        line = json.dumps(dict(event="tasks", enqueued_at=time.time() - 60)) + "\n"
        path = self.state / "events.jsonl"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(line)
        row = json.loads(self.run_cli("events", "--wait"))
        self.assertGreaterEqual(row["age_ms"], 59000)
        self.assertEqual(path.read_text(), line)

    def test_events_lock_invalid_cursor_and_failed_output_replay(self):
        (self.state / "events.jsonl").write_bytes(b'{}\n')
        with (self.state / "events.lock").open("w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            result = subprocess.run([BINARY, "events"], env=self.env, capture_output=True, timeout=10)
            self.assertEqual((1, b"", f"jeeves: another process holds {self.state / 'events.lock'}: resource temporarily unavailable\n".encode()), (result.returncode, result.stdout, result.stderr))
        cursor = self.state / "events-cursor.json"
        cursor.write_text(json.dumps({str(self.state / "events.jsonl"): -1}))
        self.assertEqual(b"", self.run_cli("events", code=1))
        cursor.write_text(json.dumps({"unused": "invalid"}))
        self.assertEqual(b"", self.run_cli("events", code=1))
        cursor.write_text(json.dumps({"unused": None, str(self.state / "events.jsonl"): None}))
        self.assertEqual(b'{}\n', self.run_cli("events"))
        cursor.unlink()
        read_fd, write_fd = os.pipe()
        os.close(read_fd)
        try:
            result = subprocess.run([BINARY, "events"], env=self.env,
                                    stdout=write_fd, stderr=subprocess.PIPE, timeout=15)
        finally:
            os.close(write_fd)
        self.assertEqual(0, result.returncode)
        self.assertFalse(cursor.exists(), "failed output advanced checkpoint")
        self.assertEqual(b'{}\n', self.run_cli("events"))

    def test_events_follow_checkpoints_only_complete_lines(self):
        stream = self.state / "events.jsonl"
        stream.write_bytes(b'{"partial":')
        p = subprocess.Popen([BINARY, "events", "--follow", "--poll", "0.01"], env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.addCleanup(lambda: p.poll() is None and p.kill())
        time.sleep(0.1)
        self.assertFalse((self.state / "events-cursor.json").exists())
        with stream.open("ab") as f:
            f.write(b'1}\n')
        cursor = self.state / "events-cursor.json"
        deadline = time.monotonic() + 5
        while not cursor.exists() and time.monotonic() < deadline:
            time.sleep(0.01)
        self.assertTrue(cursor.exists())
        self.assertEqual(len(stream.read_bytes()), json.loads(cursor.read_text())[str(stream)]["offset"])
        self.assertEqual(b'{"partial":1}\n', p.stdout.readline())
        checkpoint = cursor.read_bytes()
        cursor.unlink()
        cursor.mkdir()
        with stream.open("ab") as f:
            f.write(b'{"second":2}\n')
        out, err = p.communicate(timeout=5)
        self.assertEqual(1, p.returncode, err)
        self.assertEqual(b'{"second":2}\n', out)
        cursor.rmdir()
        cursor.write_bytes(checkpoint)
        self.assertEqual(b'{"second":2}\n', self.run_cli("events"))

    def runtime_fixture(self):
        self.rex_state = self.root / "rex.json"
        self.rex_state.write_text(json.dumps(dict(sessions={}, processes={}, calls=[])))
        self.config.update(log_dir="logs", operator=dict(name="Morgan"),
                           identity=dict(name="Synthetic Manager", actor="test-coordinator", session_id="synthetic-unused"),
                           rex=dict(session_label="Test coordination", manager_tab="Test manager"),
                           tools=dict(rex=str(ROOT / "scripts/fixtures/rex.py"), claude="claude"))
        self.save_config()
        self.env.update(JEEVES_TEST_REX=str(self.rex_state), JEEVES_TEST_RECEIPT=str(self.state / "manager.json"))

    def test_start_reuses_live_evidence_and_requires_matching_heartbeat(self):
        self.runtime_fixture()
        first = json.loads(self.run_cli("start"))
        self.assertEqual("launched", first["phase"])
        transport = json.loads(self.rex_state.read_text())
        self.assertEqual("launching", transport["intent_at_creation"]["phase"])
        self.assertEqual(0o600, (self.state / "manager.json").stat().st_mode & 0o777)
        self.assertEqual("existing-unmanaged-claude", json.loads(self.run_cli("start"))["phase"])
        for change, running in (({}, True), ({"terminal": {"backend": "rex", "server": "unix:///other.sock"}}, False), ({"block_id": "wrong"}, False), ({"session_id": "wrong"}, False), ({"enabled": False}, False), ({"pid": 2147483647}, False)):
            h = dict(terminal=first["terminal"], pid=os.getpid(), session_id=first["session_id"], block_id=first["block_id"], enabled=True)
            h.update(change)
            (self.state / "heartbeat.json").write_text(json.dumps(h))
            result = json.loads(self.run_cli("status", "--json"))
            self.assertEqual("running" if running else "existing-unmanaged-claude", result["manager"]["phase"])
            self.run_cli("status", "--width", "40")
        calls = json.loads(self.rex_state.read_text())["calls"]
        self.assertEqual(1, sum(c[0] == "new" for c in calls), "reuse launched a duplicate")
        self.run_cli("start", code=1, env=dict(self.env, JEEVES_DEPUTY="other"))

    def test_terminal_ownership_refuses_server_or_backend_switch(self):
        # Public selection/receipt contract: changing availability or configuration
        # must not reinterpret existing pane IDs or launch on another server.
        self.runtime_fixture()
        first = json.loads(self.run_cli("start"))
        owned = {"backend": "rex", "server": "unix:///synthetic.sock"}
        self.assertEqual(owned, first["terminal"])
        self.assertEqual(owned, json.loads((self.state / "terminal.json").read_text()))
        status = json.loads(self.run_cli("status", "--json"))
        self.assertEqual("pinned ownership", status["terminal_reason"])
        transport = json.loads(self.rex_state.read_text())
        transport["endpoint"] = "unix:///different.sock"
        self.rex_state.write_text(json.dumps(transport))
        for terminal in ({}, {"backend": "unknown"}):
            self.config["terminal"] = terminal
            self.save_config()
            self.run_cli("status", "--json", code=1)
        self.assertEqual(owned, json.loads((self.state / "terminal.json").read_text()))
        calls = json.loads(self.rex_state.read_text())["calls"]
        self.assertEqual(1, sum(c[0] == "new" for c in calls))

    def test_unsupported_receipt_cannot_target_rex(self):
        self.runtime_fixture()
        legacy = {"backend": "herdr", "server": "unix:///synthetic.sock"}
        for filename, data in (("terminal.json", legacy),
                               ("manager.json", {"terminal": legacy, "phase": "launched"}),
                               ("heartbeat.json", {"terminal": legacy})):
            path = self.state / filename
            path.write_text(json.dumps(data))
            result = subprocess.run([BINARY, "start"], env=self.env, capture_output=True, timeout=15)
            self.assertEqual(1, result.returncode)
            self.assertIn(b"unsupported terminal backend", result.stderr)
            self.assertEqual(data, json.loads(path.read_text()))
            self.assertEqual([], json.loads(self.rex_state.read_text())["calls"])
            path.unlink()

    def read_json(self, *args, **kw):
        data = self.run_cli(*args, "--json", **kw)
        self.assertTrue(data.endswith(b"\n"))
        obj = json.loads(data)
        if not kw.get("code"):
            self.assertEqual(("ok", 1), (obj["status"], obj["schema"]))
        return obj

    def reports_fixture(self):
        self.runtime_fixture()
        folder = self.home / "projects/alpha"
        folder.mkdir(parents=True)
        index = folder.parent / "INDEX.md"
        index.write_text("| Project | Unread | News |\n|---|---|---|\n"
                         "| Alpha | [progress](alpha/progress.md) (8), [decisions](alpha/decisions.md), [extra](more.md) | Read |\n")
        (folder / "decisions.md").write_text("# Decisions\n## Unread\n* **Call** choose\n## Log\n")
        progress = folder / "progress.md"
        progress.write_text("# Alpha 界: progress\n## Unread\n\n" + "- **Q** Needs YOU\n  detail\n> yes\n\n" * 2 +
                            "## Log\n\n* **Old** text\n")
        return progress, index

    def test_archive_reports(self):
        path, index = self.reports_fixture()
        self.run_cli("note", "alpha", "--whats-new", "界"*180, input=b"Latest")
        self.assertIn("| " + "界"*139 + "… |", index.read_text())
        self.assertEqual(3, self.read_json("read", "alpha")["archived"])
        view = self.read_json("report", "alpha", "progress")
        self.assertFalse(view["unread"])
        self.assertEqual(["Latest", "yes", "yes", "text"], [e["text"].split()[-1] for e in view["log"]])
        self.assertEqual(1, self.read_json("read", "alpha", "--decisions")["decisions"])
        self.assertIn("[extra](more.md) | — |", index.read_text())
        self.assertEqual(0, self.read_json("read", "alpha", "--all")["archived"])
        self.assertEqual(0, self.read_json("read", "--project=alpha", "--closed", "--dry-run")["archived"])
        read_help = self.run_cli("read", "--help")
        self.assertIn(b"Mark unread progress read.", read_help)
        self.assertNotIn(b"to Log", read_help)
        self.assertNotIn(b"to Log", self.run_cli("--help"))
        bad_flag = subprocess.run([BINARY, "read", "--decision"], env=self.env, capture_output=True, timeout=10)
        self.assertEqual(2, bad_flag.returncode)
        self.assertIn(b"unknown flag --decision", bad_flag.stderr)
        self.assertIn(b"Usage: jeeves", bad_flag.stderr)
        sub_help = subprocess.run([BINARY, "read", "--closed", "--help"], env=self.env, capture_output=True, timeout=10)
        self.assertEqual(2, sub_help.returncode)
        self.assertIn(b"Usage: jeeves", sub_help.stderr)
        self.assertNotIn(b"lowercase letters", sub_help.stderr)
        for args in ((), ("alpha", "--closed"), ("--project","alpha"), ("alpha","--dry-run")):
            self.run_cli("read", *args, code=2)

    def test_closed_report_preview_and_archive(self):
        path, index = self.reports_fixture()
        self.config["operator"] = {"name": "Fixture"}
        self.save_config()
        issues = [{"id": name, "status": status} for name,status in
                  [("demo-abc.1","closed"), ("demo-abc.2","open"), ("demo-abc.3","closed"),
                   ("other-abc.3","closed"), ("demo-abc.4","in_progress")]]
        (self.home / "fixture.json").write_text(json.dumps({"raw_response": json.dumps(issues)}))
        moved = ["demo-abc.1 and abc.1.", "Done\n  see `abc.1`"]
        kept = ["abc.2", "abc.1 demo-abc.4", "none", "abc.10", "abc.3", "demo-abc.1\n> abc.2",
                "demo-abc.1 _abc.2_", "demo-abc.1--abc.2", "demo-abc.1 NEEDS YOU: approve push",
                "demo-abc.1\n> Fixture: hold this"]
        path.write_text("## Unread\n" + "".join("- **Q** "+s+"\n" for s in moved+kept) + "## Log\n")
        self.run_cli("note","alpha","--decision",input=b"demo-abc.3")
        self.run_cli("note","beta","--title","Beta",input=b"abc.1")
        quiet = self.home / "projects/quiet"
        quiet.mkdir()
        (quiet / "progress.md").write_text("# Quiet: progress\n## Unread\n## Log\n- **Old** note\n")
        def files():
            return {p:p.read_bytes() for p in index.parent.rglob("*.md")}
        before = files()
        preview = self.read_json("read","--closed","--dry-run","--all")
        self.assertEqual((True,4), (preview["dry_run"],preview["archived"]))
        self.assertEqual(before,files())
        self.assertEqual(2,self.read_json("read","--closed","--project","alpha")["archived"])
        view = self.read_json("report","alpha","progress")
        for key, entries in [("unread",kept), ("log",moved)]:
            self.assertEqual(["- **Q** "+s for s in entries], [e["text"] for e in view[key]])
        self.assertEqual(2,self.read_json("read","--closed","--all")["archived"])
        settled_index = index.stat().st_mtime_ns
        time.sleep(0.01)
        self.assertEqual(0,self.read_json("read","--closed","--all")["archived"])
        self.assertEqual(settled_index, index.stat().st_mtime_ns)

    def change_args(self, entry, action="reply"):
        args = ["report", action, entry["project"], entry["kind"], "--entry", entry["id"],
                "--if-revision", entry["revision"]]
        return args + (["--stdin"] if action == "reply" else [])

    def test_report_round_trip_and_offline_delivery(self):
        path, index = self.reports_fixture()
        path.chmod(0o640)
        original = index.read_bytes()
        effects = self.root / "unexpected-actions"
        for name in ("br","jj","git"):
            tool = self.root / "tools" / name
            tool.write_text("#!/bin/sh\necho invoked >> \"$HOME/unexpected-actions\"\nexit 1\n")
            tool.chmod(0o700)
        first, second = self.read_json("unread")["entries"]
        self.assertEqual(self.read_json("unread", "alpha", "--decisions"), self.read_json("projects", "alpha"))
        args = self.change_args(second)
        # A worker cannot record a reply: the manager follows a reply receipt as an operator instruction.
        before = path.read_bytes()
        for key in ("JEEVES_WORKER_NAME", "JEEVES_WORKER_SESSION_ID", "JEEVES_WORKER_PID"):
            refused = self.read_json(*args, input=b"remove the release notes", code=1, env=dict(self.env, **{key: "7"}))
            self.assertEqual(("runtime_error", "report replies require an operator or manager session, not a worker"),
                             (refused["status"], refused["message"]))
        self.assertEqual((before, original, []), (path.read_bytes(), index.read_bytes(), self.read_json("report", "pending")["replies"]))
        reply = self.read_json(*args, input="yes\r\n\r\n## Log\n- **fake** 界".encode())
        # The reply is saved for the manager, and the answered entry leaves Unread with its reply.
        self.assertEqual(("saved", "pending", True, 1), tuple(reply[k] for k in ("result", "notification", "marked_read", "remaining")))
        self.assertEqual(0o640, path.stat().st_mode & 0o777)
        counted = original.replace(b"(8)", b"(1)").replace(b"decisions.md)", b"decisions.md) (1)").replace(b"| Read |", b"| - **Q** Needs YOU |")
        self.assertEqual(counted, index.read_bytes())
        after = self.read_json("unread")["entries"]
        self.assertEqual([first["text"]], [e["text"] for e in after])
        quote = "> Morgan (via another agent): yes\n> \n> ## Log\n> - **fake** 界"
        view = self.read_json("report", "alpha", "progress")
        self.assertEqual(reply["revision"], view["document"]["revision"])
        self.assertEqual(reply["entry_id"], view["log"][0]["id"])
        self.assertEqual([second["text"] + "\n" + quote, "* **Old** text"], [x["text"] for x in view["log"]])
        self.assertEqual("# Alpha 界: progress\n## Unread\n\n- **Q** Needs YOU\n  detail\n> yes\n\n## Log\n\n"
                         + second["text"] + "\n" + quote + "\n\n* **Old** text\n", path.read_text())
        # The old revision and the old entry ID are stale. Nothing is saved twice.
        self.assertTrue(self.read_json(*args, input=b"again", code=1)["message"].startswith("stale:"))
        self.assertTrue(self.read_json(*self.change_args(dict(second, revision=reply["revision"])), input=b"again", code=1)["message"].startswith("stale:"))
        self.read_json(*self.change_args(view["log"][0], "mark-read"), code=1)
        self.assertEqual((counted, 1), (index.read_bytes(), path.read_text().count("Morgan")))
        move = self.change_args(after[0], "mark-read")
        moved = self.read_json(*move)
        self.assertEqual(0, moved["remaining"])
        view = self.read_json("report", "alpha", "progress")
        self.assertEqual(moved["revision"], view["document"]["revision"])
        self.assertEqual(moved["entry_id"], view["log"][0]["id"])
        self.assertEqual([first["text"], second["text"] + "\n" + quote, "* **Old** text"], [x["text"] for x in view["log"]])
        self.assertEqual(original.replace(b" (8)", b"").replace(b"decisions.md)", b"decisions.md) (1)").replace(b"| Read |", b"| * **Call** choose |"), index.read_bytes())
        self.read_json(*move, code=1)
        pending = self.read_json("report", "pending")["replies"]
        self.assertEqual([quote], [x["text"] for x in pending])
        # The receipt names the entry where it now is, in Log, with the revision that the reply wrote.
        self.assertEqual(("projects/alpha/progress.md", reply["entry_id"], reply["revision"]),
                         tuple(pending[0][k] for k in ("path", "entry_id", "revision")))
        self.assertEqual(reply["entry_id"], view["log"][1]["id"])
        rid = pending[0]["id"]
        receipt = self.state / "operator-replies" / (rid + ".json")
        self.assertEqual(0o600, receipt.stat().st_mode & 0o777)
        self.assertFalse(effects.exists())
        (self.root / "tools/br").write_text(FAKE_BR)
        for _ in range(2):
            self.run_cli("watch", "--checks", "2", "--interval", "0")
            hints = [json.loads(s) for s in self.run_cli("events").splitlines()]
            self.assertEqual([[rid]], [h["ids"] for h in hints if h["event"] == "operator-replies"])
        for env in (dict(self.env, JEEVES_DEPUTY="one"), dict(self.env, JEEVES_WORKER_NAME="w")):
            self.read_json("report", "ack", rid, env=env, code=1)
            self.read_json("report", "pending", env=env, code=1)
        for _ in range(2):
            self.assertEqual("acknowledged", self.read_json("report", "ack", rid)["result"])
        self.assertFalse(self.read_json("report", "pending")["replies"])
        self.assertFalse(json.loads(self.rex_state.read_text())["calls"])
        self.assertFalse((self.home / "created.json").exists())
        self.assertFalse((self.state / "reports-recovery.json").exists())

    def test_reply_refusals_and_log(self):
        path, index = self.reports_fixture()
        original = path.read_bytes(), index.read_bytes()
        entry = self.read_json("report", "alpha", "progress")["log"][0]
        args = self.change_args(entry)
        for data in (b"", b"\n \t", b"\xff", b"\0", b"bad\r", b"\x1b[31m", b"x"*8193):
            self.read_json(*args, input=data, code=1)
        self.read_json(*args[:-1], code=2)
        self.read_json(*self.change_args(entry, "mark-read"), code=1)
        path.chmod(0o400)
        self.read_json(*args, input=b"no", code=1)
        path.chmod(0o600)
        self.assertEqual(original, (path.read_bytes(), index.read_bytes()))
        for extra in (b"## Log\n", b"not parsed\n", b"## Unexpected\n"):
            path.write_bytes(original[0] + extra)
            selected = self.read_json("unread")["entries"][0]
            self.read_json(*self.change_args(selected), input=b"yes", code=1)
            self.assertEqual(original[0] + extra, path.read_bytes())
        self.assertFalse(self.read_json("report", "pending")["replies"])
        path.write_bytes(original[0])
        # A reply to an entry in Log stays in place and changes no count.
        logged = self.read_json(*args, input=b"x"*8192)
        self.assertEqual((False, 2), (logged["marked_read"], logged["remaining"]))
        self.assertEqual(2, len(self.read_json("unread")["entries"]))
        self.assertEqual(original[1], index.read_bytes())
        self.assertEqual(logged["entry_id"], self.read_json("report", "alpha", "progress")["log"][0]["id"])

    def test_interrupted_report_recovery(self):
        path, index = self.reports_fixture()
        def change(file, updated):
            name = ".jeeves-test"
            file.with_name(name).write_bytes(updated)
            return dict(path=str(file.relative_to(self.home)), stage=name, mode=0o600,
                        old=hashlib.sha256(file.read_bytes()).hexdigest(), new=hashlib.sha256(updated).hexdigest())
        moved = path.read_bytes().replace(b"Needs YOU", b"moved")
        counts = index.read_bytes().replace(b"(8)", b"(1)")
        journal = self.state / "reports-recovery.json"
        original = index.read_bytes()
        journal.write_text(json.dumps([change(path, moved), change(index, counts)]))
        path.with_name(".jeeves-test").replace(path)
        index.write_bytes(b"edited")
        self.assertTrue(self.read_json("projects", code=1)["message"].startswith("repair:"))
        self.assertEqual(b"edited", index.read_bytes())
        self.assertTrue(journal.exists())
        index.write_bytes(original)
        self.read_json("report", "pending")
        self.assertEqual(counts, index.read_bytes())
        self.assertFalse(journal.exists())

    def test_note_and_reply_serialize(self):
        path, index = self.reports_fixture()
        args = self.change_args(self.read_json("unread")["entries"][0])
        with (self.state / "reports.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            children = [subprocess.Popen([BINARY, *cmd], env=self.env, stdin=subprocess.PIPE,
                        stdout=subprocess.PIPE, stderr=subprocess.PIPE) for cmd in
                        (["note", "alpha"], [*args, "--json"])]
            for child in children:
                child.stdin.write(b"concurrent")
                child.stdin.close()
                child.stdin = None
            time.sleep(.1)
            self.assertTrue(all(child.poll() is None for child in children))
        results = [p.communicate(timeout=10) for p in children]
        self.assertEqual(0, children[0].returncode, results)
        answer = json.loads(results[1][0])
        if children[1].returncode:
            self.assertTrue(answer["message"].startswith("stale:"))
        saved = int(children[1].returncode == 0)
        self.assertEqual(1 + saved, path.read_text().count("concurrent"))
        self.assertEqual(saved, len(self.read_json("report", "pending")["replies"]))
        self.assertIn("progress.md) (%d)" % (3 - saved), index.read_text())

    def test_reply_marks_entry_read(self):
        """A reply answers one entry and moves it, with the reply, from Unread to Log."""
        path, index = self.reports_fixture()
        decisions = path.with_name("decisions.md")
        for name in ("br", "jj", "git"):
            tool = self.root / "tools" / name
            tool.write_text("#!/bin/sh\nexit 1\n")
            tool.chmod(0o700)
        # note prints the ID of the new entry, in text and in JSON.
        text = self.run_cli("note", "alpha", input=b"Shipped the importer for demo-abc.7.").decode().splitlines()
        self.assertEqual("Added to projects/alpha/progress.md", text[0])
        shipped = text[1].removeprefix("Entry ID: ")
        self.assertEqual(["Added to projects/alpha/progress.md", "Entry ID: " + shipped], text)
        asked = json.loads(self.run_cli("note", "alpha", "--decision", "--json", input=b"NEEDS YOU: pick a port for demo-abc.8.\nDefault is 8080."))
        self.assertEqual({"status", "schema", "result", "project", "kind", "path", "entry_id", "revision"}, set(asked))
        self.assertEqual(("ok", "added", "alpha", "decisions", "projects/alpha/decisions.md"),
                         tuple(asked[k] for k in ("status", "result", "project", "kind", "path")))
        self.assertEqual(hashlib.sha256(decisions.read_bytes()).hexdigest(), asked["revision"])
        # --entry finds a progress entry or a decision, with or without the project and --decisions.
        date = time.strftime("%Y-%m-%d")
        for ident, kind, body in ((shipped, "progress", "Shipped the importer for demo-abc.7."),
                                  (asked["entry_id"], "decisions", "NEEDS YOU: pick a port for demo-abc.8.\n  Default is 8080.")):
            for args in (("alpha",), (), ("alpha", "--decisions"), ("--needs-you",) if kind == "decisions" else ()):
                found = self.read_json("unread", *args, "--entry", ident)["entries"]
                self.assertEqual([(ident, "alpha", kind, "unread", "- **%s** %s" % (date, body))],
                                 [tuple(e[k] for k in ("id", "project", "kind", "section", "text")) for e in found])
            plain = self.run_cli("unread", "alpha", "--entry", ident, "--plain").decode()
            self.assertEqual("## alpha / %s.md\n\n- **%s** %s\n" % (kind, date, body), plain)
        self.assertEqual([], self.read_json("unread", "alpha", "--entry", "0" * 64)["entries"])
        self.assertIn(b"No unread entry has this ID", self.run_cli("unread", "alpha", "--entry", "0" * 64))
        self.assertEqual(b"Nothing unread.\n", self.run_cli("unread", "--task", "nothing-9.9", "--plain"))
        # Without --entry, unread still lists progress only.
        self.assertEqual({"progress"}, {e["kind"] for e in self.read_json("unread", "alpha")["entries"]})

        def snapshot():
            return path.read_bytes(), decisions.read_bytes(), index.read_bytes()
        def entry(ident):
            return self.read_json("unread", "--entry", ident)["entries"][0]
        # A stale revision changes no file and saves no receipt.
        before = snapshot()
        stale = dict(entry(asked["entry_id"]), revision="0" * 64)
        self.assertTrue(self.read_json(*self.change_args(stale), input=b"8081", code=1)["message"].startswith("stale:"))
        self.assertEqual(before, snapshot())
        self.assertFalse(self.read_json("report", "pending")["replies"])
        # An edit by hand after the board read the file is a conflict too.
        target = entry(asked["entry_id"])
        decisions.write_bytes(decisions.read_bytes() + b"\n")
        self.assertTrue(self.read_json(*self.change_args(target), input=b"8081", code=1)["message"].startswith("stale:"))
        self.assertFalse(self.read_json("report", "pending")["replies"])
        decisions.write_bytes(before[1])

        # Reply to the decision: it moves to Log with its reply, above the older Log entries.
        decisions.write_bytes(before[1].replace(b"## Log\n", b"## Log\n\n- **Old** decision\n"))
        asked_entry = entry(asked["entry_id"])
        answer = self.read_json(*self.change_args(asked_entry), input=b"Use 8081.\nKeep 8080 free.")
        self.assertEqual(("saved", "pending", True, 1, "decisions"),
                         tuple(answer[k] for k in ("result", "notification", "marked_read", "remaining", "kind")))
        # No manager runs here. The entry is marked read, and the reply waits as a receipt: saved, not delivered.
        # Nothing wakes anyone, no event is queued, and nothing is acknowledged.
        waiting = list((self.state / "operator-replies").glob("*.json"))
        self.assertEqual(1, len(waiting))
        self.assertEqual(answer["entry_id"], json.loads(waiting[0].read_text())["entry_id"])
        self.assertFalse((self.state / "operator-replies/acknowledged").exists())
        self.assertNotIn(b"operator-replies", self.run_cli("events"))
        self.assertFalse(json.loads(self.rex_state.read_text())["calls"])
        self.assertEqual([waiting[0].stem], [p["id"] for p in self.read_json("report", "pending")["replies"]])
        quote = "> Morgan (via another agent): Use 8081.\n> Keep 8080 free."
        view = self.read_json("report", "alpha", "decisions")
        self.assertEqual(["* **Call** choose"], [e["text"] for e in view["unread"]])
        self.assertEqual([asked_entry["text"] + "\n" + quote, "- **Old** decision"], [e["text"] for e in view["log"]])
        self.assertEqual((answer["entry_id"], answer["revision"]), (view["log"][0]["id"], view["document"]["revision"]))
        self.assertEqual(before[0], path.read_bytes())
        self.assertIn("[progress](alpha/progress.md) (3), [decisions](alpha/decisions.md) (1), [extra](more.md)", index.read_text())
        self.assertEqual([], self.read_json("unread", "--entry", asked["entry_id"])["entries"])
        self.assertEqual([], self.read_json("unread", "--entry", answer["entry_id"])["entries"])
        self.assertEqual(1, self.read_json("projects")["projects"][0]["decisions"])

        # Reply to the last unread decision: the Unread heading stays, empty, and the count goes.
        last = self.read_json("unread", "alpha", "--decisions", "--task", "none")["entries"]
        self.assertEqual([], last)
        call = [e for e in self.read_json("unread", "alpha", "--decisions")["entries"] if e["kind"] == "decisions"]
        self.assertEqual(1, len(call))
        done = self.read_json(*self.change_args(call[0]), input=b"Small option.")
        self.assertEqual((True, 0), (done["marked_read"], done["remaining"]))
        self.assertEqual("# Decisions\n## Unread\n\n## Log\n\n* **Call** choose\n> Morgan (via another agent): Small option.\n\n"
                         + asked_entry["text"] + "\n" + quote + "\n\n- **Old** decision\n", decisions.read_text())
        self.assertIn("[progress](alpha/progress.md) (3), [decisions](alpha/decisions.md), [extra](more.md)", index.read_text())
        self.assertEqual(0, self.read_json("projects")["projects"][0]["decisions"])

        # Reply to the progress entry: its unread siblings and the Log stay as they are.
        siblings = [e["text"] for e in self.read_json("unread", "alpha")["entries"] if e["id"] != shipped]
        self.assertEqual(2, len(siblings))
        shipped_entry = entry(shipped)
        told = self.read_json(*self.change_args(shipped_entry), input=b"Good. Start demo-abc.9.")
        self.assertEqual((True, 2, "progress"), (told["marked_read"], told["remaining"], told["kind"]))
        view = self.read_json("report", "alpha", "progress")
        self.assertEqual(siblings, [e["text"] for e in view["unread"]])
        self.assertEqual([shipped_entry["text"] + "\n> Morgan (via another agent): Good. Start demo-abc.9.", "* **Old** text"],
                         [e["text"] for e in view["log"]])
        self.assertIn("[progress](alpha/progress.md) (2), [decisions](alpha/decisions.md), [extra](more.md)", index.read_text())
        self.assertEqual((2, 0), tuple(self.read_json("projects")["projects"][0][k] for k in ("unread", "decisions")))

        # The manager still gets every reply: three receipts, each with its entry in Log and the exact text.
        pending = self.read_json("report", "pending")["replies"]
        self.assertEqual(3, len(pending))
        by_entry = {p["entry_id"]: p for p in pending}
        for result, file, reply_text in ((answer, "decisions", quote), (done, "decisions", "> Morgan (via another agent): Small option."),
                                         (told, "progress", "> Morgan (via another agent): Good. Start demo-abc.9.")):
            receipt = by_entry[result["entry_id"]]
            self.assertEqual(("projects/alpha/%s.md" % file, reply_text), (receipt["path"], receipt["text"]))
            logged = [e for e in self.read_json("report", "alpha", file)["log"] if e["id"] == receipt["entry_id"]]
            self.assertEqual(1, len(logged), "the receipt must name an entry that exists in Log")
            self.assertTrue(logged[0]["text"].endswith(reply_text))
        self.assertEqual(answer["revision"], by_entry[answer["entry_id"]]["revision"])
        # The watcher hints once for the three receipts, and the edits are a projects-edit too.
        (self.root / "tools/br").write_text(FAKE_BR)
        self.run_cli("watch", "--checks", "2", "--interval", "0")
        hints = [json.loads(s) for s in self.run_cli("events").splitlines()]
        self.assertEqual([sorted(p["id"] for p in pending)], [sorted(h["ids"]) for h in hints if h["event"] == "operator-replies"])
        # Ack works for an entry that is in Log. The others stay pending.
        self.assertEqual("acknowledged", self.read_json("report", "ack", pending[0]["id"])["result"])
        self.assertEqual("acknowledged", self.read_json("report", "ack", pending[0]["id"])["result"])
        left = self.read_json("report", "pending")["replies"]
        self.assertEqual([p["id"] for p in pending[1:]], [p["id"] for p in left])
        for p in left:
            self.read_json("report", "ack", p["id"])
        self.assertFalse(self.read_json("report", "pending")["replies"])
        self.assertEqual(3, len(list((self.state / "operator-replies/acknowledged").glob("*.json"))))
        # read --closed has nothing left to do for the answered entries, and Log is intact.
        log_before = [e["text"] for e in self.read_json("report", "alpha", "progress")["log"]]
        self.assertEqual(2, self.read_json("read", "alpha")["archived"])
        self.assertEqual(siblings + log_before, [e["text"] for e in self.read_json("report", "alpha", "progress")["log"]])
        self.assertFalse((self.state / "reports-recovery.json").exists())

    def test_reply_edit_reaches_the_watcher(self):
        """The report watcher reports a reply that moved its entry to Log: the report, and the index for the main manager."""
        path, index = self.reports_fixture()
        def git(*args):
            return subprocess.run(["git", "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", *args],
                                  cwd=self.home, env=self.env, capture_output=True, check=True).stdout
        git("init")
        git("add", "projects")
        git("commit", "-m", "test: committed reports")
        target = self.read_json("unread")["entries"][1]
        reply = self.read_json(*self.change_args(target), input=b"yes")
        self.assertTrue(reply["marked_read"])
        def edits(env=None):
            row, = map(json.loads, self.run_cli("events", "--wait", "--poll", "0.05", env=env).splitlines())
            return row["event"], row["changed"]
        self.assertEqual(("projects-edit", ["M projects/INDEX.md", "M projects/alpha/progress.md"]), edits())
        # The owning deputy sees its report folder only. The index belongs to the main manager.
        (self.state / "deputies/alpha").mkdir(parents=True)
        (self.state / "deputies/alpha/projects.json").write_text(json.dumps({"projects": ["alpha"]}))
        self.assertEqual(("projects-edit", ["M projects/alpha/progress.md"]), edits(dict(self.env, JEEVES_DEPUTY="alpha")))
        # The receipt and the watcher hint still reach the main manager.
        self.assertEqual([reply["entry_id"]], [p["entry_id"] for p in self.read_json("report", "pending")["replies"]])

    def test_reply_recovers_after_interruption(self):
        """A reply writes the report, the index and the receipt together. An interrupted update finishes on the next command."""
        path, index = self.reports_fixture()
        target = self.read_json("unread")["entries"][1]
        old = path.read_bytes(), index.read_bytes()
        reply = self.read_json(*self.change_args(target), input=b"yes")
        receipt = next((self.state / "operator-replies").glob("*.json"))
        new = path.read_bytes(), index.read_bytes(), receipt.read_bytes()
        # Put the old files back and leave the journal of the unfinished update.
        path.write_bytes(old[0])
        index.write_bytes(old[1])
        receipt.unlink()
        def change(file, relative, before, after):
            name = ".jeeves-" + "ab" * 8
            file.with_name(name).write_bytes(after)
            return dict(path=relative, stage=name, mode=0o600, new=hashlib.sha256(after).hexdigest(),
                        old=hashlib.sha256(before).hexdigest() if before is not None else None)
        journal = self.state / "reports-recovery.json"
        journal.write_text(json.dumps([change(path, "projects/alpha/progress.md", old[0], new[0]),
                                       change(index, "projects/INDEX.md", old[1], new[1]),
                                       change(receipt, "operator-replies/" + receipt.name, None, new[2])]))
        # One file already moved before the interruption.
        path.with_name(".jeeves-" + "ab" * 8).replace(path)
        pending = self.read_json("report", "pending")["replies"]
        self.assertEqual([reply["entry_id"]], [p["entry_id"] for p in pending])
        self.assertEqual(new, (path.read_bytes(), index.read_bytes(), receipt.read_bytes()))
        self.assertFalse(journal.exists())
        self.assertEqual(1, len(self.read_json("unread")["entries"]))
        self.assertEqual(reply["entry_id"], self.read_json("report", "alpha", "progress")["log"][0]["id"])

    def test_remote_report_stdin(self):
        ssh = self.root / "ssh"
        ssh.write_text("#!/usr/bin/env python3\nimport os, sys, pathlib\n"
                       "assert 'secret draft' not in sys.argv[-1]\n"
                       "pathlib.Path(os.environ['HOME'],'sent').write_bytes(sys.stdin.buffer.read())\n"
                       "sys.stderr.write('x' * 131072)\n"
                       "if os.getenv('LOST'): sys.exit(255)\n"
                       "if os.getenv('STALE'):\n"
                       " print('{\"status\":\"runtime_error\",\"message\":\"stale: reload\",\"extra\":7}')\n"
                       " sys.exit(1)\n"
                       "print('{\"status\":\"ok\",\"schema\":1,\"result\":\"saved\"}')\n")
        ssh.chmod(0o700)
        args = "report", "reply", "a", "progress", "--entry", "id", "--if-revision", "rev", "--stdin"
        for shell in ("sh", "fish"):
            env = dict(self.env, JEEVES_HOST="synthetic.invalid", JEEVES_REMOTE_BIN="/bin/fixture",
                       JEEVES_REMOTE_SHELL=shell, JEEVES_SSH=str(ssh))
            self.read_json(*args, input=b"secret draft\n", env=env)
            self.assertEqual(b"secret draft\n", (self.root / "sent").read_bytes())
            self.read_json(*args, input=b"x"*8193, code=1, env=env)
            self.assertEqual(b"secret draft\n", (self.root / "sent").read_bytes())
            error = self.read_json(*args, input=b"one shot", code=1, env=dict(env, LOST="1"))
            self.assertIn("unknown", error["message"])
            stale = self.read_json(*args, input=b"one shot", code=1, env=dict(env, STALE="1"))
            self.assertEqual(7, stale["extra"])

    def test_report_projections(self):
        progress, index = self.reports_fixture()
        before = progress.read_bytes(), index.read_bytes()
        view = self.read_json("projects")
        self.assertEqual(index.read_text(), view["index"]["text"])
        self.assertEqual([dict(project="alpha", title="Alpha 界", documents=["progress", "decisions"], unread=2, decisions=1, needs_you=2)], view["projects"])
        report = self.read_json("report", "alpha", "progress")
        self.assertEqual(hashlib.sha256(before[0]).hexdigest(), report["document"]["revision"])
        self.assertEqual("* **Old** text", report["log"][0]["text"])
        entries = self.read_json("unread", "--decisions")["entries"]
        self.assertEqual(["progress", "progress", "decisions"], [x["kind"] for x in entries])
        self.assertEqual(report["unread"], self.read_json("unread", "alpha", "--needs-you", "--decisions")["entries"])
        self.assertNotEqual(entries[0]["id"], entries[1]["id"])
        self.assertEqual(before, (progress.read_bytes(), index.read_bytes()))
        progress.write_text(progress.read_text().replace("## Unread", "## Unread\n- **New** 🎉"))
        self.assertEqual(entries[1]["id"], self.read_json("unread")["entries"][2]["id"])
        index.unlink()
        self.assertIsNone(self.read_json("projects")["index"])
        self.assertEqual("usage_error", self.read_json("report", "../a", "progress", code=2)["status"])

    def test_decision_filters(self):
        """One decision: --task is a whole Bead ID and --project is a whole name, in plain text and JSON."""
        self.runtime_fixture()
        root = self.home / "projects"
        table = "| Project | Unread | News |\n|---|---|---|\n"
        for name in ("alpha", "alpha-int"):
            (root / name).mkdir(parents=True)
            table += f"| {name} | [progress]({name}/progress.md), [decisions]({name}/decisions.md) | News |\n"
            (root / name / "decisions.md").write_text("# Decisions\n## Unread\n"
                "* **Call** Use the small option for `demo-3qm.331`.\n## Log\n")
        (root / "INDEX.md").write_text(table)
        (root / "alpha/progress.md").write_text("# Alpha: progress\n## Unread\n\n"
            "- **A** NEEDS YOU: approve demo-3qm.331.\n  Reply here.\n\n"
            "- **B** NEEDS YOU: approve (demo-3qm.33), then demo-3qm.33.1.\n\n"
            "- **C** Shipped 3qm.331 and work--9zz.4.\n\n"
            "- **D** Older note about demo-3qm.3 and x3qm.331.\n\n## Log\n\n* **Old** demo-3qm.331 text\n")
        (root / "alpha-int/progress.md").write_text("# Alpha int: progress\n## Unread\n\n"
            "- **E** NEEDS YOU: demo-3qm.331 also here.\n\n## Log\n")

        def names(*args):
            return [e["project"] + ":" + e["text"].split("**")[1] for e in self.read_json(*args)["entries"]]
        self.assertEqual(["alpha:A", "alpha:C", "alpha-int:E"], names("unread", "--task", "demo-3qm.331"))
        self.assertEqual(["alpha:A", "alpha:C", "alpha-int:E"], names("unread", "--task", "3qm.331"))
        self.assertEqual(["alpha:B"], names("unread", "--task", "demo-3qm.33"))
        self.assertEqual(["alpha:B"], names("unread", "--task", "3qm.33.1"))
        self.assertEqual(["alpha:C"], names("unread", "--task", "9zz.4"))
        for miss in ("3qm", "qm.331", "demo-3qm", "other-9zz.44", "3qm.3311", "x3qm.33"):
            self.assertEqual([], names("unread", "--task", miss), miss)
        # A project is the whole folder name. alpha never includes alpha-int.
        self.assertEqual(["alpha:A", "alpha:C"], names("unread", "alpha", "--task", "demo-3qm.331"))
        self.assertEqual(["alpha-int:E"], names("unread", "alpha-int", "--task", "demo-3qm.331"))
        self.assertEqual(["alpha:A"], names("unread", "alpha", "--needs-you", "--task", "demo-3qm.331"))
        self.assertEqual(["alpha:A", "alpha:C", "alpha:Call"], names("unread", "alpha", "--decisions", "--task", "demo-3qm.331"))
        self.assertEqual(names("unread", "alpha", "--decisions", "--task", "demo-3qm.331"), names("projects", "alpha", "--task", "demo-3qm.331"))
        self.assertEqual(["alpha:A", "alpha:B"], names("projects", "alpha", "--needs-you"))
        self.assertEqual(["alpha:A", "alpha:B", "alpha-int:E"], names("projects", "--needs-you"))
        self.assertEqual("runtime_error", self.read_json("unread", "alph", "--task", "demo-3qm.331", code=1)["status"])
        chosen = self.read_json("unread", "alpha")["entries"][1]
        self.assertEqual([chosen], self.read_json("unread", "--entry", chosen["id"])["entries"])
        self.assertEqual([chosen], self.read_json("unread", "alpha", "--needs-you", "--entry", chosen["id"])["entries"])
        self.assertEqual([], self.read_json("unread", "alpha-int", "--entry", chosen["id"])["entries"])
        self.assertEqual([], self.read_json("unread", "--entry", "0" * 64)["entries"])
        self.assertEqual([], self.read_json("unread", "--task", "3qm.33", "--entry", self.read_json("unread", "alpha")["entries"][0]["id"])["entries"])
        plain = self.run_cli("unread", "alpha", "--needs-you", "--task", "demo-3qm.331", "--plain").decode()
        self.assertEqual("## alpha / progress.md\n\n- **A** NEEDS YOU: approve demo-3qm.331.\n  Reply here.\n", plain)
        self.assertEqual(plain, self.run_cli("unread", "alpha", "--needs-you", "--task", "demo-3qm.331").decode())
        self.assertEqual(b"Nothing unread.\n", self.run_cli("unread", "--task", "3qm.3311", "--plain"))
        plain = self.run_cli("projects", "alpha-int", "--task", "3qm.331", "--plain").decode()
        self.assertEqual(["## alpha-int / progress.md", "## alpha-int / decisions.md"], [l for l in plain.splitlines() if l.startswith("##")])
        self.assertIn(b"PROJECT", self.run_cli("projects", "--plain"))

        tasks = [issue("demo-3qm.33", status="open", labels=["project:alpha", "jeeves:needs-you"]),
                 issue("demo-3qm.331", status="in_progress", labels=["project:alpha"]),
                 issue("demo-9zz.4", status="in_progress", labels=["project:alpha-int", "jeeves:needs-you"]),
                 issue("demo-9zz.5", status="deferred", labels=["project:alpha"]),
                 issue("loose", status="open")]
        self.seed(needs=[tasks[0], tasks[2]], active=[tasks[1], tasks[2]], inventory=tasks, ready=[tasks[4]])
        runs = self.state / "workers/runs"
        runs.mkdir(parents=True)
        (runs / "w.json").write_text(json.dumps(dict(name="w", task_id="demo-3qm.331", cwd=str(self.root), phase="launched",
            block_id="b", agent=dict(program="pi"), terminal=dict(backend="rex", server="unix://offline"))))

        def ids(*args):
            view = self.read_json("tasks", *args)
            self.assertEqual({"status", "schema", "tasks", "workers"}, set(view))
            for w in view["workers"]:
                self.assertIn(w["task_id"], [t["id"] for t in view["tasks"]])
            return [t["id"] for t in view["tasks"]]
        self.assertEqual(["demo-3qm.33", "demo-3qm.331", "demo-9zz.5"], ids("--project", "alpha"))
        self.assertEqual(["demo-9zz.4"], ids("--project", "alpha-int"))
        self.assertEqual([], ids("--project", "alph"))
        self.assertEqual(["demo-3qm.33", "demo-9zz.4"], ids("--needs-you"))
        self.assertEqual(["demo-3qm.33"], ids("--project", "alpha", "--needs-you"))
        self.assertEqual(["demo-3qm.331"], ids("--task", "demo-3qm.331"))
        self.assertEqual(["demo-3qm.33"], ids("--task", "demo-3qm.33"))
        self.assertEqual(["demo-3qm.33"], ids("--task", "3qm.33"))
        self.assertEqual(["demo-9zz.5"], ids("--task", "9zz.5"))
        for miss in ("3qm", "qm.33", "demo-3qm", "3qm.3", "other-3qm.33", "m.33"):
            self.assertEqual([], ids("--task", miss), miss)
        self.assertEqual([], ids("--task", "demo-3qm.331", "--needs-you"))
        self.assertEqual([], ids("--task", "demo-3qm.331", "--project", "alpha-int"))
        self.assertEqual(["w"], [w["name"] for w in self.read_json("tasks", "--task", "demo-3qm.331")["workers"]])
        self.assertEqual({"status", "ready", "active", "inbox", "workers"}, set(json.loads(self.run_cli("tasks", "--json"))))
        plain = self.run_cli("tasks", "--project", "alpha", "--needs-you", "--plain", "--width", "100").decode()
        self.assertEqual(["ID", "TITLE", "OWNER", "PROJECT", "STATE"], plain.splitlines()[0].split())
        self.assertEqual(1, plain.count("demo-"))
        self.assertIn("demo-3qm.33 ", plain)
        self.assertIn("needs-you", plain)
        self.assertEqual("No matching tasks.\n", self.run_cli("tasks", "--task", "3qm.3", "--width", "100").decode())
        for command in ("tasks", "unread", "projects"):
            usage = self.run_cli(command, "--help").decode()
            for flag in ("--task ID", "--needs-you", "--open", "--background"):
                self.assertIn(flag, usage, command)

    def test_overview_runs_group_queries_together_after_the_epic_query(self):
        self.config.update(terminal=dict(backend="rex"), tools=dict(rex=str(self.root / "offline")))
        self.save_config()
        task = issue("p.1", status="in_progress")
        self.seed(epics=[issue("p")], needs=[task], inventory=[task, issue("later", status="deferred")],
                  review=[task], active=[task], ready=[issue("a", status="open")], inbox=[issue("q", status="open")])
        marks = self.root / "marks"
        marks.mkdir()
        br = self.root / "tools/br"
        real = br.rename(br.with_name("br-real"))
        # The epic query runs alone. Each group query waits for a second one.
        br.write_text(f"""#!{sys.executable}
import os, sys, time
from pathlib import Path
marks, alone, real = Path({str(marks)!r}), Path({str(self.root / "epic.running")!r}), {str(real)!r}
if "epic" in sys.argv:
    if list(marks.iterdir()): sys.exit("a group query ran before the epic query")
    alone.touch()
    time.sleep(0.1)
    alone.unlink()
else:
    if alone.exists(): sys.exit("a group query overlapped the epic query")
    (marks/str(os.getpid())).touch()
    deadline = time.time()+10
    while len(list(marks.iterdir())) < 2:
        if time.time() > deadline: sys.exit("no concurrent query")
        time.sleep(0.01)
os.execv(real, [real]+sys.argv[1:])
""")
        br.chmod(0o755)
        view = self.read_json("overview")
        self.assertEqual(7, len(list(marks.iterdir())))
        self.assertEqual(["p.1", "a", "q", "later"], [t["id"] for t in view["tasks"]])
        self.assertEqual(["needs-you", "needs-review", "active"], view["tasks"][0]["groups"])

    def test_overview_holds_only_the_newest_closed_tasks(self):
        self.config.update(terminal=dict(backend="rex"), tools=dict(rex=str(self.root / "offline")))
        self.save_config()
        stamp = lambda n: f"2026-01-01T00:{n // 60:02}:{n % 60:02}Z"
        closed = [issue(f"old.{n:03}", status="closed", labels=["project:alpha"], updated_at=stamp(n)) for n in range(120)]
        kept = [issue("now.1", status="in_progress"), issue("now.2", status="open"), issue("now.3", status="blocked"),
                issue("now.4", status="deferred"), issue("now.5", status="open", labels=["jeeves:needs-you"])]
        self.seed(needs=[kept[4]], active=[kept[0]], inventory=closed[:60] + kept + closed[60:])
        view = self.read_json("overview")
        rows = {t["id"]: t for t in view["tasks"]}
        # Every task that is not closed stays. Of 120 closed tasks, only the 50 that closed last stay.
        self.assertEqual({t["id"] for t in kept} | {f"old.{n:03}" for n in range(70, 120)}, set(rows))
        self.assertEqual(["inventory"], rows["old.119"]["groups"])
        # Ten times as many closed tasks do not make the answer larger.
        more = [issue(f"older.{n:04}", status="closed", updated_at="2025-01-01T00:00:00Z") for n in range(1200)]
        self.seed(needs=[kept[4]], active=[kept[0]], inventory=more + closed + kept)
        self.assertEqual(set(rows), {t["id"] for t in self.read_json("overview")["tasks"]})
        # A lookup of one task by ID still finds a task that closed long ago.
        self.seed(needs=[kept[4]], active=[kept[0]], inventory=closed + kept)
        self.assertEqual(["old.003"], [t["id"] for t in self.read_json("tasks", "--task", "old.003")["tasks"]])
        self.assertEqual(50, len(self.read_json("tasks", "--project", "alpha")["tasks"]))

    def test_overview_without_terminal(self):
        self.config.update(terminal=dict(backend="rex"), tools=dict(rex=str(self.root / "offline")))
        self.save_config()
        task = issue("p.1", status="in_progress", labels=["project:alpha"], description="private brief")
        self.seed(epics=[issue("p", labels=["jeeves:deputy:one"])], needs=[task, issue("done", status="closed")],
                  inventory=[task, issue("done", status="closed"), issue("later", status="deferred")],
                  review=[task], active=[task], ready=[issue("a", status="open")], inbox=[issue("q", status="open")])
        runs = self.state / "workers/runs"
        runs.mkdir(parents=True)
        (runs / "w.json").write_text(json.dumps(dict(name="w", task_id="missing", cwd=str(self.root), phase="launched",
            block_id="b", agent=dict(program="pi"), terminal=dict(backend="rex", server="unix://offline"))))
        view = self.read_json("overview")
        self.assertEqual(dict(manager="unknown", deputies=1, running=0, unknown=1), view["health"])
        self.assertEqual(["p.1", "a", "q", "done", "later"], [t["id"] for t in view["tasks"]])
        self.assertEqual(["needs-you", "needs-review", "active"], view["tasks"][0]["groups"])
        self.assertNotIn("private brief", json.dumps(view))
        self.assertEqual("unknown", view["workers"][0]["live"])
        self.assertTrue(view["warnings"])
        deputy = self.read_json("overview", env=dict(self.env, JEEVES_DEPUTY="one"))
        self.assertEqual(["p.1"], [t["id"] for t in deputy["tasks"]])
        self.assertFalse(deputy["workers"])
        self.seed(fail=True)
        self.assertEqual("runtime_error", self.read_json("overview", code=1)["status"])

    def test_pinned_worker_evidence(self):
        repo = self.root / "repos/demo"
        plans = repo / ".agents/plans"
        plans.mkdir(parents=True)
        self.config.update(repositories=dict(root=str(repo.parent)))
        self.save_config()
        self.seed(details={"t": issue("t", labels=["project:a"])})
        runs = self.state / "workers/runs"
        runs.mkdir(parents=True)
        receipt = runs / "w.json"
        receipt.write_text(json.dumps(dict(name="w", task_id="t", cwd=str(repo), phase="launched")))
        def git(*args):
            return subprocess.check_output(["git", "-c", "user.name=Fixture", "-c", "user.email=test@example.invalid",
                                            "-c", "commit.gpgsign=false", *args], cwd=repo, env=self.env)
        git("init", "-q")
        pins = []
        for content in ("base", "head"):
            (repo / "text").write_text(content)
            git("add", "text")
            git("commit", "-qm", content)
            pins.append(git("rev-parse", "HEAD").decode().strip())
        (repo / "text").write_text("unpublished")
        diff = plans / "out.diff"
        diff.write_bytes(git("diff", *pins))
        (plans / "plan.md").write_text("review")
        manifest = self.home / "projects/a/architecture/evidence.json"
        manifest.parent.mkdir(parents=True)
        plan = dict(worker="w", task="t", path=".agents/plans/plan.md", base=None, head=None)
        export = dict(plan, path=".agents/plans/out.diff", base=pins[0], head=pins[1])
        manifest.write_text(json.dumps(dict(items=[plan, export])))
        self.assertEqual(1, len(self.read_json("artifacts", "a")["items"]))
        args = "artifacts", "a", "--worker", "w"
        items = self.read_json(*args)["items"]
        self.assertEqual(["architecture", "diff", "plan"], [item["source"] for item in items])
        pinned = items[1]
        read = "artifact", "a", pinned["id"], "--if-revision", pinned["revision"]
        self.assertEqual(diff.read_text(), self.read_json(*read)["text"])
        diff.write_text("not pinned")
        self.read_json(*read, code=1)
        for invalid in (dict(export, head="HEAD"), dict(plan, path=".agents/plans/../private.md")):
            manifest.write_text(json.dumps(dict(items=[invalid])))
            self.read_json(*args, code=1)
        manifest.write_text(json.dumps(dict(items=[plan])))
        receipt.unlink()
        self.read_json(*args, code=1)

    def test_rex_viewer_exports_keep_the_file_type_and_bytes(self):
        research = self.home / "projects/a/research"
        research.mkdir(parents=True)
        files = {"diagram.PNG": b"\x89PNG\r\n\x1a\n\x00", "page.html": b"<h1>Report</h1>",
                 "notes.pdf": b"%PDF-1.7\n\x00", "figure.svg": b"<svg/>"}
        for name, data in files.items():
            (research / name).write_bytes(data)
        items = self.read_json("artifacts", "a")["items"]
        self.assertEqual(set(files), {Path(item["path"]).name for item in items})
        for item in items:
            name = Path(item["path"]).name
            page = self.read_json("artifact", "a", item["id"], "--if-revision", item["revision"])
            copy = Path(page["viewer_path"])
            self.assertEqual(name, copy.name)
            self.assertEqual(files[name], copy.read_bytes())

    def test_artifact_pages_and_confinement(self):
        research = self.home / "projects/a/research"
        research.mkdir(parents=True)
        text = research / "a.md"
        text.write_text("a" * 65535 + "界")
        (research / "b.bin").write_bytes(b"\xff\x00")
        first, second = self.read_json("artifacts", "a")["items"]
        def open_item(item, offset=0, **kw):
            return self.read_json("artifact", "a", item["id"], "--if-revision", item["revision"], "--offset", str(offset), **kw)
        page = open_item(first)
        self.assertEqual(65535, page["next"])
        self.assertEqual("界", open_item(first, page["next"])["text"])
        open_item(first, 65536, code=1)
        self.assertIsNone(open_item(second)["text"])
        self.assertIsNone(open_item(first, env=dict(self.env, JEEVES_FORWARDED="1"))["viewer_path"])
        copy = Path(page["viewer_path"])
        self.assertEqual(("evidence", first["revision"], "a.md"), copy.parts[-3:])
        self.assertEqual(0o400, copy.stat().st_mode & 0o777)
        evidence = copy.parent.parent
        old, fresh, link = (evidence / (c * 64) for c in "abc")
        old.write_text("expired")
        os.utime(old, (1, 1))
        fresh.write_text("recent")
        link.symlink_to(fresh)
        copy.unlink()
        copy.parent.rmdir()
        copy.parent.write_bytes(text.read_bytes())
        self.assertEqual(str(copy), open_item(first)["viewer_path"])
        self.assertFalse(old.exists())
        self.assertTrue(link.is_symlink())
        self.assertEqual("recent", fresh.read_text())
        text.write_text("changed")
        self.assertTrue(open_item(first, code=1)["message"].startswith("stale:"))
        self.assertTrue(copy.read_text().endswith("界"))
        text.unlink()
        text.symlink_to(self.home / "config/jeeves.json")
        self.read_json("artifacts", "a", code=1)
        self.read_json("artifacts", "../a", code=2)

    def test_inventory_classifies_all_layers_before_probing(self):
        self.housekeeping_fixture()
        rex = Path(self.env["JEEVES_TEST_REX"])
        terminal = dict(creator_name="com.superlogical.terminal", flavor="com.superlogical.terminal.shell",
                        ui=["terminal"], host_id="local")
        layers = [dict(blocks=[dict(terminal, block_id="shell", availability=None),
                               dict(terminal, block_id="remote", host="away"),
                               dict(terminal, block_id="retry", availability={"state": "blocked"}),
                               dict(terminal, block_id="failed")]),
                  dict(floating=True, blocks=[dict(terminal, block_id="custom", creator_name="org.jeeves.cockpit",
                                                   flavor="org.jeeves.cockpit.board", label="Board"),
                                              dict(terminal, block_id="bad", creator_name="")])]
        window = dict(window_id="w", layers=layers, label="Other")
        rex.write_text(json.dumps(dict(sessions=dict(s=dict(label="demo", windows=[window])),
                      processes=dict(shell=dict(foreground=dict(pid=os.getpid(), argv0="fish", cwd=str(self.root)))),
                      fail_process=["failed"])))
        result = json.loads(self.run_cli("housekeeping", "--json"))
        tab = result["tabs"][0]["windows"][0]
        self.assertTrue(tab["protected"])
        self.assertEqual(["terminal", "remote", "unavailable", "failed", "nonterminal", "unknown"],
                         [b["probe"] for b in tab["blocks"]])
        self.assertEqual("Board", tab["blocks"][4]["title"])
        self.assertTrue(all(not b["cwd"] and not b["idle_shell"] for b in tab["blocks"][1:]))
        self.assertIn("synthetic process failure", tab["blocks"][3]["error"])
        calls = [c for c in json.loads(rex.read_text())["calls"]
                 if len(c) >= 4 and c[-2].startswith("com.superlogical.terminal.")]
        # The panes are probed together, so the order of the calls is free.
        self.assertEqual([("process", "failed"), ("process", "shell"), ("title", "shell")],
                         sorted((c[-2].split(".")[-1], json.loads(c[-1])["block_id"]) for c in calls))

    def test_single_owner_even_after_lost_dispatch_reply(self):
        self.runtime_fixture()
        agent = self.root / "tools/claude"
        agent.write_text(f"""#!{sys.executable}
import json, os, sys
print(json.dumps([os.getpid(), os.environ['JEEVES_WORKER_PID'], sys.argv[-1]]), flush=True)
sys.stdin.readline()
""")
        agent.chmod(0o700)
        self.config["tools"]["claude"] = str(agent)
        self.save_config()
        brief = self.root / "brief.md"
        brief.touch()
        path = self.state / "workers/runs/review.json"
        self.env["JEEVES_TEST_RECEIPT"] = str(path)
        self.rex_state.write_text(json.dumps(dict(fail_after_create=True)))
        launch = ["worker", "launch", "--name", "review", "--task", "review.1",
                  "--cwd", str(self.root), "--brief", str(brief), "--prompt", "private prompt"]
        self.run_cli(*launch, code=1)
        wire = json.loads(self.rex_state.read_text())
        argv = next(c for c in wire["calls"] if c[0] == "new")
        pane = argv[argv.index("--") + 1:]
        self.assertNotIn("private prompt", str(pane))
        self.assertEqual(wire["intent_at_creation"]["nonce"], pane[pane.index("--claim") + 1])
        env = dict(self.env, REX_BLOCK="block:1")
        def dispatch():
            return subprocess.Popen(pane, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                    stderr=subprocess.PIPE, bufsize=0)
        with dispatch() as first, dispatch() as second:
            try:
                results = []
                for child in (first, second):
                    self.assertTrue(select.select([child.stdout], [], [], 5)[0])
                    results.append(child.stdout.readline())
                self.assertEqual(1, sum(map(bool, results)))
                owner, denied = (first, second) if results[0] else (second, first)
                self.assertEqual(1, denied.wait(timeout=5))
                self.assertIn(b"already consumed", denied.stderr.read())
                rec = json.loads(path.read_text())
                self.assertEqual([owner.pid, str(owner.pid), "private prompt"], json.loads(next(filter(bool, results))))
                self.assertEqual(owner.pid, rec["claim"]["pid"])
                self.assertTrue(rec["claim"]["started"])
                self.assertEqual("block:1", rec["claim"]["block_id"])
                self.assertEqual("session:1", rec["claim"]["session_id"])
                self.assertEqual("window:1", rec["window_id"])
                self.assertEqual(1, rec["generation"])
                self.assertNotIn("nonce", rec)
                self.run_cli(*launch, code=1)
                retry = subprocess.run(pane, env=env, capture_output=True, timeout=5)
                self.assertEqual(1, retry.returncode)
                self.assertEqual(rec, json.loads(path.read_text()))
                identity = dict(env, JEEVES_WORKER_NAME="review", JEEVES_WORKER_PID=str(owner.pid),
                                JEEVES_WORKER_SESSION_ID=rec["agent_session_id"])
                self.run_cli("worker", "attach", env=dict(identity, JEEVES_WORKER_PID=str(os.getpid())), code=1)
                self.assertEqual(rec, json.loads(path.read_text()))
                self.assertEqual(b"", self.run_cli("events"))
                rec["claimed_at"] -= 61
                path.write_text(json.dumps(rec))
                alert = json.loads(self.run_cli("events"))
                self.assertEqual(("worker-unattached", "review", "review.1", "block:1", 1),
                                 tuple(alert[k] for k in ("event", "worker", "task_id", "block_id", "generation")))
                self.assertEqual("unattached", json.loads(self.run_cli("worker", "list", "--json"))["workers"][0]["live"])
                self.assertEqual(b"", self.run_cli("events"))
                self.run_cli("worker", "attach", "--id", rec["agent_session_id"], "--path", "/synthetic/log", env=identity)
                attached = json.loads(path.read_text())
                self.assertEqual(dict(id=rec["agent_session_id"], path="/synthetic/log", source="hook"), attached["native"])
                self.run_cli("worker", "attach", env=identity)
                self.assertEqual(attached, json.loads(path.read_text()))
                self.assertNotIn(b"unattached", self.run_cli("worker", "list"))
            finally:
                for child in (first, second):
                    child.kill()

    def resume_fixture(self, program):
        self.runtime_fixture()
        agent = self.root / "tools" / program
        agent.write_text(f"""#!{sys.executable}
import json, os, sys
print(json.dumps([os.getpid(), os.environ['JEEVES_WORKER_SESSION_ID'], sys.argv[1:]]), flush=True)
sys.stdin.readline()
""")
        agent.chmod(0o700)
        self.config["tools"][program] = str(agent)
        self.config["agents"] = dict(worker=dict(program=program))
        self.save_config()
        self.env.update(CLAUDE_CONFIG_DIR=str(self.root / ".claude"),
                        ANTIGRAVITY_APP_DATA_DIR=str(self.root / "agy"))
        self.receipt = self.state / "workers/runs/review.json"
        self.env["JEEVES_TEST_RECEIPT"] = str(self.receipt)
        brief = self.root / "secret-brief.md"
        brief.touch()
        launch = json.loads(self.run_cli("worker", "launch", "--name", "review", "--task", "review.1",
                                         "--cwd", str(self.root), "--brief", str(brief), "--read-only"))
        brief.unlink()
        sid = launch["agent_session_id"]
        self.identity = dict(self.env, JEEVES_WORKER_SESSION_ID=sid, JEEVES_WORKER_NAME="review")
        if program == "pi":
            self.log = self.root / "saved session.jsonl"
            self.identity["PI_SESSION_FILE"] = str(self.log)
            entries = [dict(type="session", id=sid, cwd=str(self.root)), dict(type="message", message=dict(role="user"))]
        elif program == "claude":
            project = "".join(c if c.isalnum() else "-" for c in str(self.root))
            self.log = self.root / ".claude/projects" / project / (sid + ".jsonl")
            entries = [dict(type="user", sessionId=sid, cwd=str(self.root), message=dict(role="user"))]
        else:
            self.identity["ANTIGRAVITY_CONVERSATION_ID"] = "native-123"
            self.log = self.root / "agy/brain/native-123/.system_generated/logs/transcript.jsonl"
            entries = [dict(type="USER_INPUT", step_index=0, content="synthetic")]
        self.log.parent.mkdir(parents=True, exist_ok=True)
        self.log.write_text("".join(json.dumps(x) + "\n" for x in entries))
        self.run_worker(self.pane(), attach=True)
        self.rex_state.write_text(json.dumps(dict(calls=[])))  # server restart
        return json.loads(self.receipt.read_text())

    def pane(self):
        calls = json.loads(self.rex_state.read_text())["calls"]
        argv = next(c for c in reversed(calls) if "--claim" in c)
        return argv[argv.index("--") + 1:]

    def run_worker(self, pane, attach=False, retry=False):
        env = dict(self.env, REX_BLOCK="block:1")  # preview.2 supplies no REX_SESSION
        with subprocess.Popen(pane, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE) as child:
            try:
                self.assertTrue(select.select([child.stdout], [], [], 5)[0])
                line = child.stdout.readline()
                if not line:
                    self.fail(child.stderr.read())
                pid, sid, args = json.loads(line)
                self.assertEqual((child.pid, self.identity["JEEVES_WORKER_SESSION_ID"]), (pid, sid))
                if retry:
                    self.refuse_resume("alive but deaf (pane block:1)")
                    duplicate = subprocess.run(pane, env=env, capture_output=True, timeout=5)
                    self.assertEqual(1, duplicate.returncode)
                    self.assertIn(b"already consumed", duplicate.stderr)
                if attach:
                    self.run_cli("worker", "attach", env=dict(self.identity, JEEVES_WORKER_PID=str(pid)))
                    if retry:
                        self.refuse_resume("worker already running")
                        row, = json.loads(self.run_cli("worker", "list", "--json"))["workers"]
                        self.assertEqual(("review", pid, 2, True, False),
                                         tuple(row[k] for k in ("name", "pid", "generation", "attached", "resumable")))
                return args
            finally:
                child.stdin.close()
                child.wait(timeout=5)

    def refuse_resume(self, reason):
        before = self.receipt.read_bytes()
        result = subprocess.run([BINARY, "worker", "resume", "review"], env=self.env, capture_output=True, timeout=10)
        self.assertEqual((1, b"", f"jeeves: {reason}\n".encode()), (result.returncode, result.stdout, result.stderr))
        self.assertEqual(before, self.receipt.read_bytes())

    def test_resume_decisions(self):
        rec = self.resume_fixture("pi")
        native = rec["native"]
        history = self.log.read_text()
        header, message = history.splitlines()
        missing = "No saved conversation. No worker started."
        inspect = "unknown owner or remote host; inspect the worker receipt and pane"
        pending = "unclaimed intent; wait 60 seconds"
        for label, changes, contents, reason in [
            ("legacy", dict(claim=None), history, inspect),
            ("remote", dict(host_id="remote"), history, inspect),
            ("remote server", dict(terminal=dict(backend="rex", server="unix:///other")), history, inspect),
            ("bad pid", dict(claim=dict(rec["claim"], pid=0)), history, self.unknown_owner("review", "contradictory: claim without a process")),
            ("unknown phase", dict(phase="other"), history, self.unknown_owner("review", "incomplete: no known phase")),
            ("plugin", dict(plugin_review=True), history, "plugin review workers cannot resume"),
            ("no native", dict(native=None), history, missing),
            ("wrong id", dict(native=dict(native, id="other")), history, missing),
            ("relative", dict(native=dict(native, path="relative.jsonl")), history, missing),
            ("no file", {}, None, missing),
            ("empty", {}, "", missing),
            ("no messages", {}, header, missing),
            ("bad tail", {}, history + "{", missing),
            ("two sessions", {}, history * 2, missing),
            ("wrong header", {}, history.replace(native["id"], "other"), missing),
            ("wrong cwd", {}, history.replace(str(self.root), "/"), missing),
            ("missing header", {}, message, missing),
            ("launch intent", dict(phase="launching", claim=None, nonce="old"), history, pending),
            ("resume intent", dict(phase="resuming", claim=None, nonce="old"), history, pending),
            ("dispatch", dict(phase="launched", claim=None, nonce="old"), history, pending),
            ("expired no log", dict(phase="launching", claim=None, nonce="old", started_at=1), None, missing),
        ]:
            with self.subTest(label=label):
                self.receipt.write_text(json.dumps(dict(rec, **changes)))
                if contents is None:
                    self.log.unlink(missing_ok=True)
                else:
                    self.log.write_text(contents)
                self.refuse_resume(reason)
        self.assertFalse(any("--claim" in c for c in json.loads(self.rex_state.read_text())["calls"]))
        self.log.write_text(history)
        for phase in ("launching", "resuming"):
            old = dict(rec, phase=phase, claim=None, nonce="old", started_at=1)
            self.receipt.write_text(json.dumps(old))
            self.run_cli("worker", "resume", "review")
            self.assertNotEqual("old", json.loads(self.receipt.read_text())["nonce"])
            self.refuse_resume(pending)
            self.run_cli("worker", "exec", "review", "--claim", "old", code=1)

    def test_concurrent_pi_resume_and_park(self):
        rec = self.resume_fixture("pi")
        self.run_cli("worker", "park", "review")
        row, = json.loads(self.run_cli("worker", "list", "--json"))["workers"]
        self.assertEqual(("dormant", True, False), (row["live"], row["resumable"], row["attached"]))
        self.assertIn(b"RESUME", self.run_cli("worker", "list"))
        cmd = [BINARY, "worker", "resume", "review"]
        with subprocess.Popen(cmd, env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as a, \
                subprocess.Popen(cmd, env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as b:
            results = [p.communicate(timeout=10) for p in (a, b)]
            self.assertEqual([0, 1], sorted([a.returncode, b.returncode]))
            self.assertIn(b"unclaimed intent", next(stderr for stdout, stderr in results if not stdout))
        intent = json.loads(self.rex_state.read_text())["intent_at_creation"]
        self.assertEqual(("resuming", 2, rec["native"]), (intent["phase"], intent["generation"], intent["native"]))
        self.assertNotIn("claim", intent)
        self.assertNotIn("attached_at", intent)
        pane = self.pane()
        saved = self.log.read_bytes()
        self.log.write_bytes(b"{")
        before = self.receipt.read_bytes()
        denied = subprocess.run(pane, env=self.env, capture_output=True, timeout=5)
        self.assertEqual(1, denied.returncode)
        self.assertIn(b"No saved conversation", denied.stderr)
        self.assertEqual(before, self.receipt.read_bytes())
        self.log.write_bytes(saved)
        args = self.run_worker(pane, attach=True, retry=True)
        self.assertEqual(["--session", str(self.log)], args[-2:])
        self.assertIn("--extension", args)
        self.assertIn("--tools", args)
        self.check_resume_calls(args)

    def check_resume_calls(self, args):
        for forbidden in ("--session-id", "--fork-session", "--latest", "--continue", "secret-brief", "Read the task brief"):
            self.assertNotIn(forbidden, str(args))
        mutations = []
        for call in json.loads(self.rex_state.read_text())["calls"]:
            if call[0] == "-S":
                call = call[2:]
            if call[0] == "api":
                self.assertIn(call[2], ("server.status", "session.view", "session.list_blocks", "session.set_block_label"))
            elif call[0] not in ("whoami", "ls"):
                mutations.append(call[0])
        self.assertEqual(["new"], mutations)

    def test_claude_resume_lost_reply_and_dead_claim(self):
        rec = self.resume_fixture("claude")
        self.rex_state.write_text(json.dumps(dict(fail_after_create=True)))
        self.run_cli("worker", "resume", "review", code=1)
        self.refuse_resume("unclaimed intent; wait 60 seconds")
        args = self.run_worker(self.pane(), attach=True, retry=True)
        self.assertEqual(["--resume", rec["agent_session_id"],
                          "Jeeves resume: start your event reader, report your last verified step, and wait."], args[-3:])
        self.check_resume_calls(args)
        claimed = json.loads(self.receipt.read_text())
        self.assertEqual(("session:1", "window:1", "block:1"),
                         tuple(claimed[k] for k in ("session_id", "window_id", "block_id")))
        self.assertEqual(3, json.loads(self.run_cli("worker", "resume", "review"))["generation"])
        self.run_worker(self.pane())  # exits after claim without attaching
        self.assertEqual(4, json.loads(self.run_cli("worker", "resume", "review"))["generation"])

    def test_agy_resume_requires_environment_identity(self):
        rec = self.resume_fixture("agy")
        for native in (None, dict(rec["native"], source="hook"), dict(rec["native"], id="")):
            self.receipt.write_text(json.dumps(dict(rec, native=native)))
            self.refuse_resume("No agy conversation ID recorded from ANTIGRAVITY_CONVERSATION_ID. No worker started.")
        self.receipt.write_text(json.dumps(rec))
        self.run_cli("worker", "resume", "review")
        args = self.run_worker(self.pane(), attach=True, retry=True)
        self.assertEqual(["--conversation", "native-123", "-i",
                          "Jeeves resume: start your event reader, report your last verified step, and wait."], args[-4:])
        self.check_resume_calls(args)

    def test_overview_jump_targets(self):
        self.runtime_fixture()
        self.run_cli("start")
        deputy = self.state / "deputies/alpha"
        deputy.mkdir(parents=True)
        brief = self.root / "brief.md"
        brief.write_text("Inspect only.")
        self.env["JEEVES_TEST_RECEIPT"] = str(self.state / "workers/runs/review.json")
        launch = json.loads(self.run_cli("worker", "launch", "--name", "review", "--task", "review.1",
                                         "--cwd", str(self.root), "--brief", str(brief)))
        wire = json.loads(self.rex_state.read_text())
        session = wire["sessions"]["session:1"]
        session["windows"].append(dict(window_id="deputy", label="Jeeves deputy: alpha",
                                       layers=[dict(blocks=[dict(block_id="alpha")])]))
        wire["processes"]["alpha"] = wire["processes"]["block:1"]
        self.rex_state.write_text(json.dumps(wire))
        self.seed(epics=[issue("review", labels=["jeeves:deputy:alpha"])],
                  needs=[issue("review.1", status="in_progress", labels=["jeeves:needs-you"])])
        overview = self.read_json("overview")
        worker, = overview["workers"]
        manager, deputy = overview["coordinators"]
        self.assertEqual(("review", "needs_you", launch["block_id"], str(self.root)),
                         tuple(worker[k] for k in ("name", "attention_state", "block_id", "cwd")))
        self.assertEqual(("manager", "running", "block:1"), (manager["role"], manager["live"], manager["block_id"]))
        self.assertEqual(("Synthetic Manager-alpha", "alpha"), (deputy["name"], deputy["block_id"]))
        self.assertEqual(deputy["name"], overview["tasks"][0]["coordinator"])

        self.seed(details={"review.1": issue("review.1", status="in_progress")})
        rev = self.read_json("tasks", "detail", "review.1")["revision"]
        result = self.read_json("tasks", "close", "review.1", "--if-revision", rev)
        self.assertEqual("skipped", result["result"])
        self.assertIn("live worker", result["reason"])

    def test_task_close_requires_operator_and_current_revision(self):
        self.runtime_fixture()
        task = issue("case.1", status="open", labels=["project:sample", "jeeves:needs-you", "jeeves:needs-review"])
        data = dict(details={"case.1": task})
        self.seed(**data)
        def close_args():
            rev = self.read_json("tasks", "detail", "case.1")["revision"]
            return ("tasks", "close", "case.1", "--if-revision", rev)
        args = close_args()
        for key in ("JEEVES_DEPUTY", "JEEVES_WORKER_NAME", "JEEVES_FORWARDED"):
            self.run_cli(*args, "--json", env=dict(self.env, **{key:"alpha"}), code=1)
        data["epics"] = [issue("case", labels=["jeeves:deputy:alpha"])]
        self.seed(**data)
        self.assertIn("stale", self.read_json(*args, code=1)["message"])
        args = close_args()
        self.seed(**data, blocked=True)
        self.read_json(*args, code=1)
        self.assertEqual(task, json.loads((self.home / "fixture.json").read_text())["details"]["case.1"])
        self.seed(**data)
        self.assertEqual("closed", self.read_json(*args)["result"])
        saved = json.loads((self.home / "fixture.json").read_text())["details"]["case.1"]
        self.assertEqual(("closed", ["project:sample"]), (saved["status"], saved["labels"]))

    def test_task_comment_requires_current_question_and_owner(self):
        self.runtime_fixture()
        task = issue("case.1", status="open", description="Pick a color",
                     comments=[dict(author="Team", text="NEEDS YOU: blue?", created_at="today")])
        data = dict(details={"case.1": task})
        self.seed(**data)
        def review():
            view = self.read_json("tasks", "detail", "case.1")
            self.assertEqual(task["comments"], view["task"]["comments"])
            return ("tasks", "reply", "case.1", "--if-revision", view["revision"], "--stdin")
        args = review()
        data["epics"] = [issue("case", labels=["jeeves:deputy:alpha"])]
        self.seed(**data)
        self.assertIn("stale", self.read_json(*args, input=b"reply body", code=1)["message"])
        args = review()
        task["comments"][0]["text"] = "NEEDS YOU: green?"
        self.seed(**data)
        self.assertIn("stale", self.read_json(*args, input=b"reply body", code=1)["message"])
        args = review()
        for key in ("JEEVES_DEPUTY", "JEEVES_WORKER_NAME", "JEEVES_FORWARDED"):
            self.run_cli(*args, "--json", input=b"reply body", env=dict(self.env, **{key:"alpha"}), code=1)
        comment = self.home / "comment.json"
        self.assertFalse(comment.exists())
        result = self.read_json(*args, input=b"reply body")
        self.assertEqual(("saved", "queued", "Synthetic Manager-alpha"),
                         (result["result"], result["notification"], result["coordinator"]))
        self.assertEqual(["case.1", "> Morgan (via another agent): reply body"], json.loads(comment.read_text()))
        events = self.state / "deputies/alpha/events.jsonl"
        event = json.loads(events.read_text())
        self.assertEqual(("task-reply", "case.1"), (event["event"], event["task_id"]))
        self.assertNotIn("reply body", events.read_text())
        self.assertFalse((self.state / "events.jsonl").exists())
        self.assertFalse(list(self.state.glob("task-reply-*.md")))
        events.unlink()
        events.mkdir()
        result = self.read_json(*args, input=b"second reply")
        self.assertEqual(("saved", "failed"), (result["result"], result["notification"]))

    def test_worker_list_empty_rex_session(self):
        self.runtime_fixture()
        brief = self.root / "brief.md"
        brief.write_text("Inspect only.")
        self.env["JEEVES_TEST_RECEIPT"] = str(self.state / "workers/runs/review.json")
        launch = json.loads(self.run_cli("worker", "launch", "--name", "review", "--task", "review.1",
                                         "--cwd", str(self.root), "--brief", str(brief)))
        wire = json.loads(self.rex_state.read_text())
        sid = launch["session_id"]
        empty = dict(revision=35, session_id=sid, label="Review")
        for view, listing, live in [
            (empty, {"blocks": []}, "pane-gone"),
            (dict(empty, revision=0, windows=None), {}, "pane-gone"),
            (dict(empty, windows=[]), {"blocks": None}, "pane-gone"),
            (dict(session_id=sid), {}, "unknown"),
            (dict(revision=35), {}, "unknown"),
            (dict(revision=35, session_id="other"), {}, "unknown"),
            (dict(session_id=sid, revision=-1), {}, "unknown"),
            (dict(session_id=sid, revision="35"), {}, "unknown"),
            (dict(empty, windows={}), {}, "unknown"),
            (dict(empty, windows=[dict(window_id="w")]), {}, "unknown"),
            (dict(empty, windows=[dict(window_id="w", layers=[{}])]), {}, "unknown"),
            (dict(empty, windows=[dict(window_id="w", layers=None)]), {}, "pane-gone"),
            (dict(empty, windows=[dict(window_id="w", layers=[dict(blocks=None)])]), {}, "pane-gone"),
            (empty, {"blocks": {}}, "unknown"),
            (empty, {"blocks": [{"block_id": launch["block_id"]}]}, "unknown"),
        ]:
            with self.subTest(view=view, listing=listing):
                wire["view"] = view
                wire["list_blocks"] = listing
                self.rex_state.write_text(json.dumps(wire))
                worker, = json.loads(self.run_cli("worker", "list", "--json"))["workers"]
                self.assertEqual(live, worker["live"])

    def unknown_owner(self, name, reason):
        return (f"cannot establish worker ownership: receipt {name}.json is {reason}. Inspect it, then repair it or "
                f"move it out of {self.state / 'workers/runs'}. Jeeves does not delete it")

    def invalid_receipts(self, name="ghost"):
        """Receipts that parse as JSON but do not prove one worker, task and working copy."""
        whole = dict(name=name, task_id="ghost.1", cwd=str(self.root), phase="launched")
        claim = dict(pid=os.getpid(), started="synthetic start", session_id="group", block_id="pane")
        return [("incomplete: no task_id", dict(name=name)),
                ("incomplete: no task_id", dict(whole, task_id=" \t")),
                ("incomplete: no absolute cwd", dict(name=name, task_id="ghost.1", phase="launched")),
                ("incomplete: no absolute cwd", dict(whole, cwd="relative/copy")),
                ("incomplete: no known phase", dict(name=name, task_id="ghost.1", cwd=str(self.root))),
                ("incomplete: no known phase", dict(whole, phase="stopped")),
                ("named for another worker", dict(whole, name="beta")),
                ("named for another worker", dict(whole, name="../" + name)),
                ("contradictory: empty launch token", dict(whole, nonce="")),
                ("contradictory: claim without a process", dict(whole, claim=dict(claim, pid=0))),
                ("contradictory: claim without a process", dict(whole, claim=dict(claim, started=""))),
                ("contradictory: launch intent without one unclaimed token", dict(whole, phase="launching")),
                ("contradictory: launch intent without one unclaimed token", dict(whole, phase="resuming", nonce="n", claim=claim)),
                ("contradictory: dormant without one past owner", dict(whole, phase="dormant")),
                ("contradictory: dormant without one past owner", dict(whole, phase="dormant", nonce="n", claim=claim))]

    def unreadable_receipts(self):
        """Yield one receipt entry that proves nothing about ownership, then remove it."""
        ghost = self.state / "workers/runs/ghost.json"
        ghost.parent.mkdir(parents=True, exist_ok=True)
        outside = self.root / "outside-receipt.json"
        outside.write_text(json.dumps(dict(name="ghost", task_id="ghost.1", cwd=str(self.root), phase="launched")))
        partial = [(reason, lambda data=data: ghost.write_text(json.dumps(data))) for reason, data in self.invalid_receipts()]
        for reason, make in (("not a valid worker receipt", lambda: ghost.write_text('{"name": "ghost", "cwd":')),
                             ("not a valid worker receipt", lambda: ghost.write_text('{"name": 7}')),
                             ("not a valid worker receipt", lambda: ghost.write_text("{}")),
                             *partial,
                             ("not a regular file", lambda: ghost.symlink_to(outside)),
                             ("not a regular file", lambda: ghost.symlink_to(self.root / "absent")),
                             ("not a regular file", ghost.mkdir)):
            make()
            before = os.lstat(ghost)
            with self.subTest(reason=reason):
                yield ghost, reason
            after = os.lstat(ghost)
            self.assertEqual((before.st_ino, before.st_size, before.st_mtime_ns), (after.st_ino, after.st_size, after.st_mtime_ns))
            ghost.rmdir() if ghost.is_dir() and not ghost.is_symlink() else ghost.unlink()

    def test_unreadable_worker_receipt_blocks_launch_and_resume(self):
        self.runtime_fixture()
        brief = self.root / "brief.md"
        brief.touch()
        receipt = self.state / "workers/runs/review.json"
        self.env["JEEVES_TEST_RECEIPT"] = str(receipt)
        launch = ("worker", "launch", "--name", "review", "--task", "review.1", "--cwd", str(self.root), "--brief", str(brief))
        wire = self.rex_state.read_text()

        def refused(*args):
            result = subprocess.run([BINARY, *args], env=self.env, capture_output=True, timeout=15)
            self.assertEqual((1, b""), (result.returncode, result.stdout))
            return result.stderr.decode()

        for ghost, reason in self.unreadable_receipts():
            self.rex_state.write_text(wire)
            message = refused(*launch)
            self.assertIn(f"cannot establish worker ownership: receipt ghost.json is {reason}.", message)
            self.assertIn("Jeeves does not delete it", message)
            self.assertEqual(["ghost.json"], os.listdir(receipt.parent))
            self.assertFalse((self.state / "workers/agy").exists())
            self.assertFalse(any("new" in call for call in json.loads(self.rex_state.read_text())["calls"]))
            listed = json.loads(self.run_cli("worker", "list", "--json"))
            self.assertEqual(("ok", [], [dict(receipt="ghost.json", reason=reason)]),
                             (listed["status"], listed["workers"], listed["unreadable"]))
            self.assertEqual(f"error: worker receipt ghost.json is {reason}; ownership is unknown\n".encode(),
                             self.run_cli("worker", "list"))
        self.rex_state.write_text(wire)
        self.assertEqual("launched", json.loads(self.run_cli(*launch))["phase"])
        listed = json.loads(self.run_cli("worker", "list", "--json"))
        self.assertEqual((["review"], []), ([w["name"] for w in listed["workers"]], listed["unreadable"]))
        saved = receipt.read_bytes()
        calls = len(json.loads(self.rex_state.read_text())["calls"])
        for ghost, reason in self.unreadable_receipts():
            self.assertIn(f"receipt ghost.json is {reason}.", refused("worker", "resume", "review"))
            self.assertEqual(saved, receipt.read_bytes())
            self.assertFalse(any("new" in call for call in json.loads(self.rex_state.read_text())["calls"][calls:]))
            listed = json.loads(self.run_cli("worker", "list", "--json"))
            self.assertEqual((["review"], ["ghost.json"]),
                             ([w["name"] for w in listed["workers"]], [u["receipt"] for u in listed["unreadable"]]))
            table = self.run_cli("worker", "list")
            self.assertIn(b"review", table)
            self.assertIn(b"error: worker receipt ghost.json", table)
        self.assertNotIn("cannot establish worker ownership", refused("worker", "resume", "review"))

    def test_invalid_worker_receipt_cannot_be_stopped_resumed_or_parked(self):
        self.resume_fixture("pi")
        runs = self.receipt.parent
        modern = self.receipt.read_bytes()
        outside = self.root / "outside-receipt.json"
        outside.write_bytes(modern)

        def refused(name, reason):
            wire = self.rex_state.read_text()
            for action in ("stop", "resume", "park"):
                result = subprocess.run([BINARY, "worker", action, name], env=self.env, capture_output=True, timeout=15)
                self.assertEqual((1, b"", f"jeeves: {self.unknown_owner(name, reason)}\n"), (result.returncode, result.stdout, result.stderr.decode()), action)
            for claim in ("exec", "attach"):
                args = ("exec", name, "--claim", "n") if claim == "exec" else ("attach",)
                env = dict(self.identity, JEEVES_WORKER_NAME=name, JEEVES_WORKER_PID=str(os.getpid()))
                result = subprocess.run([BINARY, "worker", *args], env=env, capture_output=True, timeout=15)
                self.assertEqual((1, f"jeeves: {self.unknown_owner(name, reason)}\n"), (result.returncode, result.stderr.decode()), claim)
            # No command reached the terminal host, and no agent rules directory appeared.
            self.assertEqual(wire, self.rex_state.read_text())
            self.assertFalse((self.state / "workers/agy").exists())

        def untouched(path, make):
            make()
            before = os.lstat(path)
            yield
            after = os.lstat(path)
            self.assertEqual((before.st_ino, before.st_size, before.st_mtime_ns), (after.st_ino, after.st_size, after.st_mtime_ns))
            path.unlink()

        # The target receipt itself is partial, contradictory or named for another worker.
        for reason, data in self.invalid_receipts("review"):
            with self.subTest(reason=reason, data=data):
                for _ in untouched(self.receipt, lambda: self.receipt.write_text(json.dumps(data))):
                    refused("review", reason)
                    listed = json.loads(self.run_cli("worker", "list", "--json"))
                    self.assertEqual(([], [dict(receipt="review.json", reason=reason)]), (listed["workers"], listed["unreadable"]))
        # A symlink to a complete receipt outside the directory proves nothing.
        for target in (outside, self.root / "absent"):
            for _ in untouched(self.receipt, lambda: self.receipt.symlink_to(target)):
                refused("review", "not a regular file")
        self.assertEqual(modern, outside.read_bytes())
        # A hard link shares its bytes with a file that another program can change.
        for _ in untouched(self.receipt, lambda: os.link(outside, self.receipt)):
            refused("review", "not a regular file")
        # alpha.json holds a complete receipt for beta. Neither name gives authority.
        alpha = runs / "alpha.json"
        beta = dict(json.loads(modern), name="beta")
        for _ in untouched(alpha, lambda: alpha.write_text(json.dumps(beta))):
            refused("alpha", "named for another worker")
            result = subprocess.run([BINARY, "worker", "stop", "beta"], env=self.env, capture_output=True, timeout=15)
            self.assertEqual((1, b"jeeves: no recorded worker named beta\n"), (result.returncode, result.stderr))
            # The cockpit asks for JSON. The refusal then arrives on stdout, with the reason.
            result = subprocess.run([BINARY, "worker", "stop", "beta", "--json"], env=self.env, capture_output=True, timeout=15)
            self.assertEqual((1, dict(status="runtime_error", message="no recorded worker named beta"), b""),
                             (result.returncode, json.loads(result.stdout), result.stderr))
        self.assertEqual([], os.listdir(runs))

        # A complete modern receipt and an old receipt with no claim still work.
        self.receipt.write_bytes(modern)
        row, = json.loads(self.run_cli("worker", "list", "--json"))["workers"]
        self.assertEqual(("review", "pane-gone", True), (row["name"], row["live"], row["resumable"]))
        self.run_cli("worker", "park", "review")
        self.assertEqual("resuming", json.loads(self.run_cli("worker", "resume", "review"))["phase"])
        old = dict(name="old", task_id="old.1", cwd=str(self.root), phase="launched", session_id="session:9",
                   window_id="window:9", block_id="block:9", terminal=json.loads(modern)["terminal"])
        (runs / "old.json").write_text(json.dumps(old))
        listed = json.loads(self.run_cli("worker", "list", "--json"))
        self.assertEqual((["old", "review"], []), ([w["name"] for w in listed["workers"]], listed["unreadable"]))
        result = subprocess.run([BINARY, "worker", "resume", "old"], env=self.env, capture_output=True, timeout=15)
        self.assertEqual((1, b"jeeves: unknown owner or remote host; inspect the worker receipt and pane\n"), (result.returncode, result.stderr))
        self.assertEqual(old, json.loads((runs / "old.json").read_text()))
        cleared = json.loads(self.run_cli("worker", "stop", "old", "--json"))
        self.assertEqual(("ok", 1, "old", "cleared"), tuple(cleared[k] for k in ("status", "schema", "name", "phase")))
        self.assertEqual(["review.json"], os.listdir(runs))

    def test_worker_stop_refuses_a_worker_that_changed_after_confirmation(self):
        """worker stop --expect-* stops only the worker that the caller reviewed. A changed receipt gets no signal."""
        self.runtime_fixture()
        tool = self.root / "tools/pi"
        tool.symlink_to(shutil.which("sleep"))  # ps reports the link name, as it does for a real agent.
        self.config["tools"]["pi"] = str(tool)
        self.config["agents"] = dict(worker=dict(program="pi"))
        self.save_config()
        runs = self.state / "workers/runs"
        runs.mkdir(parents=True)
        owned = dict(backend="rex", server="unix:///synthetic.sock")
        transport = dict(sessions={}, processes={}, calls=[])
        agents = {}

        def worker(name, n):
            child = subprocess.Popen([str(tool), "600"], cwd=self.root)
            self.addCleanup(lambda: (child.kill(), child.wait()))
            agents[name] = child
            block = f"block:{n}"
            transport["sessions"][f"session:{n}"] = dict(label="Work", windows=[
                dict(window_id=f"window:{n}", label=name, layers=[dict(blocks=[dict(block_id=block)])])])
            transport["processes"][block] = dict(foreground=dict(pid=child.pid, argv0=str(tool), cwd=str(self.root)))
            receipt = dict(name=name, title=name, task_id=f"job.{n}", cwd=str(self.root), phase="launched", generation=2,
                           agent=dict(program="pi"), agent_session_id=f"agent-{n}", terminal=owned,
                           session_id=f"session:{n}", window_id=f"window:{n}", block_id=block)
            (runs / f"{name}.json").write_text(json.dumps(receipt))
            return receipt

        def confirmed(receipt):
            return ("--expect-task", receipt["task_id"], "--expect-generation", str(receipt["generation"]),
                    "--expect-agent-session", receipt["agent_session_id"], "--expect-block", receipt["block_id"])

        def stop(name, *flags):
            self.rex_state.write_text(json.dumps(transport))
            result = subprocess.run([BINARY, "worker", "stop", name, *flags, "--json"], env=self.env, capture_output=True, timeout=30)
            self.assertEqual(b"", result.stderr)
            calls = json.loads(self.rex_state.read_text())["calls"]
            return result.returncode, json.loads(result.stdout), calls

        def refused(name, flags, reason):
            path = runs / f"{name}.json"
            before = path.read_bytes()
            code, reply, calls = stop(name, *flags)
            self.assertEqual((1, dict(status="runtime_error", message=f"worker {name} changed after it was confirmed ({reason}); nothing stopped")),
                             (code, reply))
            # No signal, no terminal call (so no tab close) and no receipt change.
            self.assertIsNone(agents[name].poll())
            self.assertEqual(([], before), (calls, path.read_bytes()))

        alpha = worker("alpha", 1)
        beta = worker("beta", 2)
        seen = confirmed(alpha)
        self.rex_state.write_text(json.dumps(transport))
        (self.state / "terminal.json").write_text(json.dumps(owned))
        listed = {w["name"]: w for w in json.loads(self.run_cli("worker", "list", "--json"))["workers"]}
        # worker list gives the caller every value that the flags compare.
        self.assertEqual(seen, confirmed(listed["alpha"]))
        self.assertEqual("running", listed["alpha"]["live"])
        # After the review, the same name gets a new generation, task, agent session or pane.
        for change, reason in ((dict(generation=3), "generation is now 3, not 2"),
                               (dict(task_id="job.9"), "task is now job.9, not job.1"),
                               (dict(agent_session_id="agent-9", generation=1), "generation is now 1, not 2"),
                               (dict(agent_session_id="agent-9"), "agent session is now agent-9, not agent-1"),
                               (dict(block_id="block:2", window_id="window:2", session_id="session:2"), "pane is now block:2, not block:1")):
            with self.subTest(change=change):
                (runs / "alpha.json").write_text(json.dumps(dict(alpha, **change)))
                refused("alpha", seen, reason)
        # One flag alone also holds: each supplied value must match.
        refused("alpha", ("--expect-generation", "2", "--expect-block=block:1"), "pane is now block:2, not block:1")
        bad = subprocess.run([BINARY, "worker", "stop", "alpha", "--expect-generation", "two"], env=self.env, capture_output=True, timeout=15)
        self.assertEqual(2, bad.returncode)
        self.assertIn(b"invalid integer for --expect-generation: two", bad.stderr)
        self.assertIsNone(agents["alpha"].poll())

        # A batch: alpha resumed after the review, beta did not change. alpha refuses and beta stops.
        (runs / "alpha.json").write_text(json.dumps(dict(alpha, generation=3)))
        refused("alpha", seen, "generation is now 3, not 2")
        code, reply, calls = stop("beta", *confirmed(beta))
        self.assertEqual((0, "stopped", agents["beta"].pid, True), (code, reply["phase"], reply["pid"], reply["tab_closed"]))
        self.assertEqual(-signal.SIGTERM, agents["beta"].wait(timeout=5))
        closed = [json.loads(c[-1]) for c in calls if c[-2] == "block.close"]
        self.assertEqual([dict(session_id="session:2", block_id="block:2")], closed)
        self.assertEqual(["alpha.json"], os.listdir(runs))
        self.assertIsNone(agents["alpha"].poll())
        transport = json.loads(self.rex_state.read_text())
        transport["calls"] = []

        # The plain command still stops the worker that the receipt names now.
        code, reply, calls = stop("alpha")
        self.assertEqual((0, "stopped", agents["alpha"].pid), (code, reply["phase"], reply["pid"]))
        self.assertEqual(-signal.SIGTERM, agents["alpha"].wait(timeout=5))
        self.assertEqual([], os.listdir(runs))

    @unittest.skipUnless(shutil.which("jj") and shutil.which("git") and os.geteuid() != 0, "requires jj, git and a non-root user")
    def test_housekeeping_trash_without_read_access(self):
        # macOS denies a read-only open of ~/.Trash to a process without Full Disk Access.
        # A Trash that the owner can write and search, but not read, has the same effect.
        old = self.housekeeping_fixture()
        repo = old.parent / "project.root"
        old.joinpath(".jj").rmdir()
        old.rmdir()
        repo.joinpath(".jj").rmdir()
        self.config["tools"].update(jj=shutil.which("jj"), git=shutil.which("git"))
        self.save_config()
        (self.home / ".beads/issues.jsonl").write_text("")

        def jj(*args, cwd=repo):
            return subprocess.check_output([self.config["tools"]["jj"], *args], cwd=cwd, env=self.env, stderr=subprocess.PIPE)
        jj("git", "init")
        (repo / "file").write_text("base")
        jj("commit", "-m", "base")
        jj("bookmark", "create", "main", "-r", "@-")
        forgotten = [repo.with_name("project.v3-" + name) for name in ("mailbox", "probes", "rex-links")]
        landed = repo.with_name("project.setup")
        for path in (*forgotten, landed):
            jj("workspace", "add", "--name", path.name, str(path), "-r", "main")
        for path in forgotten:
            jj("workspace", "forget", path.name)
        marked = {**{p: "forgotten" for p in forgotten}, landed: "landed"}

        def rows():
            report = json.loads(self.run_cli("housekeeping", "--json"))
            self.assertFalse(report["errors"], report["errors"])
            return {Path(x["path"]): x for x in report["items"] if x["kind"] == "workspace"}

        def act(path):
            return subprocess.run([BINARY, "housekeeping", "act", "--kind", "trash-workspace", "--target", str(path),
                                   "--yes", "--expect", marked[path], "--json"], env=self.env, capture_output=True, timeout=15)
        found = rows()
        self.assertEqual({p: (s, ["trash-workspace"]) for p, s in marked.items()},
                         {p: (found[p]["status"], found[p]["safe_actions"]) for p in marked})
        trash = self.root / ".Trash"
        trash.mkdir()
        self.addCleanup(lambda: trash.exists() and trash.chmod(0o700))

        # A Trash that refuses the move leaves every folder and registration in place and names the cause.
        trash.chmod(0o500)
        for path in (forgotten[0], landed):
            result = act(path)
            self.assertEqual((1, b""), (result.returncode, result.stderr))
            self.assertEqual(f"cannot move {path} to {trash} (permission denied); folder left in place, "
                             f"jj forget ran: {'true' if path == landed else 'false'}", json.loads(result.stdout)["message"])
            self.assertEqual("base", (path / "file").read_text())
        self.assertEqual("forgotten", rows()[landed]["status"])
        marked[landed] = "forgotten"

        trash.chmod(0o300)
        with self.assertRaises(PermissionError):
            os.listdir(trash)
        for path in marked:
            result = act(path)
            self.assertEqual((0, b""), (result.returncode, result.stderr), result.stdout)
            self.assertEqual(dict(status="ok", schema=1, action="trash-workspace", target=str(path), forgot=False,
                                  destination=str(trash / path.name)), json.loads(result.stdout))
            self.assertFalse(path.exists())
        trash.chmod(0o700)
        self.assertEqual(sorted(p.name for p in marked), sorted(os.listdir(trash)))
        self.assertEqual({}, {p: x for p, x in rows().items() if p in marked})
        self.assertNotIn(b"project.setup:", jj("workspace", "list"))

    def test_unreadable_worker_receipt_blocks_housekeeping(self):
        old = self.housekeeping_fixture()
        repo = old.parent / "project.root"
        old.joinpath(".jj").rmdir()
        old.rmdir()
        repo.joinpath(".jj").rmdir()
        self.config["tools"].update(jj=shutil.which("jj"), git=shutil.which("git"))
        self.save_config()
        (self.home / ".beads/issues.jsonl").write_text("")

        def jj(*args, cwd=repo):
            return subprocess.check_output([self.config["tools"]["jj"], *args], cwd=cwd, env=self.env, stderr=subprocess.PIPE)
        jj("git", "init")
        (repo / "file").write_text("base")
        jj("commit", "-m", "base")
        jj("bookmark", "create", "main", "-r", "@-")
        landed = repo.with_name("project.work")
        gone = repo.with_name("project.gone")
        for path in (landed, gone):
            jj("workspace", "add", "--name", path.name.split(".")[1], str(path), "-r", "main")
        saved = self.root / "saved-checkout"
        gone.rename(saved)
        trash = self.root / ".Trash"
        actions = {landed: "trash-workspace", gone: "forget-workspace"}

        def report():
            data = json.loads(self.run_cli("housekeeping", "--json"))
            return data["errors"], {Path(x["path"]): x for x in data["items"] if x["kind"] == "workspace"}

        def act(path, **kwargs):
            return subprocess.run([BINARY, "housekeeping", "act", "--kind", actions[path], "--target", str(path), "--yes", "--json"],
                                  env=self.env, capture_output=True, timeout=15, **kwargs)

        errors, rows = report()
        self.assertEqual(([], {p: [a] for p, a in actions.items()}), (errors, {p: rows[p]["safe_actions"] for p in actions}))
        registered = jj("workspace", "list")
        for ghost, reason in self.unreadable_receipts():
            errors, rows = report()
            self.assertEqual([f"worker receipt ghost.json is {reason}; workspace ownership is unknown"], errors)
            for path in actions:
                self.assertEqual(("unreadable worker receipt ghost.json", []), (rows[path]["reason"], rows[path]["safe_actions"]))
                result = act(path)
                self.assertEqual(1, result.returncode)
                self.assertEqual("action not safe for this target: unreadable worker receipt ghost.json", json.loads(result.stdout)["message"])
                self.assertEqual(b"", result.stderr)
            self.assertIn(b"ghost.json", self.run_cli("housekeeping", "--plain"))
            self.assertEqual(registered, jj("workspace", "list"))
            self.assertEqual("base", (landed / "file").read_text())
            self.assertFalse(trash.exists())
            self.assertFalse((self.state / "workers.lock").exists())
        for path in (gone, landed):
            result = act(path)
            self.assertEqual(0, result.returncode, result.stderr)
            self.assertTrue(json.loads(result.stdout)["forgot"])
        self.assertEqual("base", (trash / landed.name / "file").read_text())
        self.assertNotIn(b"work:", jj("workspace", "list"))
        self.assertNotIn(b"gone:", jj("workspace", "list"))
        self.assertTrue(saved.is_dir())

    def test_mixed_manager_probe_targets(self):
        self.runtime_fixture()
        self.run_cli("start")
        wire = json.loads(self.rex_state.read_text())
        layer = wire["sessions"]["session:1"]["windows"][0]["layers"][0]
        shell = layer["blocks"][0]
        viewer = dict(block_id="v", creator_name="com.superlogical.viewer",
                      flavor="com.superlogical.viewer.file", ui=["terminal"])
        for blocks, code in [
            ([shell, viewer], 0),
            ([dict(viewer, creator_name="com.superlogical.fs", flavor="com.superlogical.fs.browser")], 0),
            ([dict(shell, host="remote")], 1),
            ([dict(shell, host_id="other")], 1),
            ([dict(shell, availability={"state": "retry"})], 1),
            ([dict(shell, creator_name="")], 1),
        ]:
            layer["blocks"], wire["calls"] = blocks, []
            self.rex_state.write_text(json.dumps(wire))
            result = json.loads(self.run_cli("status", "--json", code=code))
            probes = [c for c in json.loads(self.rex_state.read_text())["calls"]
                      if len(c) >= 4 and c[-2].startswith("com.superlogical.terminal.")]
            if len(blocks) == 2:
                self.assertEqual("block:1", result["manager"]["block_id"])
                probe, = probes
                self.assertEqual(["-S", "unix:///synthetic.sock", "api", "call",
                                  "com.superlogical.terminal.process"], probe[:-1])
                self.assertEqual({"session_id": "session:1", "block_id": "block:1"}, json.loads(probe[-1]))
            else:
                self.assertFalse(probes)
                self.assertIsNone(result.get("manager"))

    def test_terminal_session_ambiguity_quotes_the_label(self):
        self.runtime_fixture()
        transport = json.loads(self.rex_state.read_text())
        self.config["terminal"] = {"backend": "rex", "session_label": "Selected session"}
        self.save_config()
        transport["sessions"] = {key: dict(label="Selected session", windows=[]) for key in ("one", "two")}
        self.rex_state.write_text(json.dumps(transport))
        result = subprocess.run([BINARY, "status", "--json"], env=self.env, capture_output=True, timeout=10)
        self.assertEqual((1, b""), (result.returncode, result.stderr))
        self.assertEqual('multiple Rex sessions named "Selected session"; ask the operator which to use', json.loads(result.stdout)["message"])

    def test_start_does_not_confirm_a_multi_pane_creation(self):
        self.runtime_fixture()
        self.rex_state.write_text(json.dumps(dict(extra_pane=True)))
        self.run_cli("start", code=1)
        self.assertEqual("launching", json.loads((self.state / "manager.json").read_text())["phase"])
        self.run_cli("start")  # Discover the live manager rather than launching another.
        self.assertEqual(1, sum(c[0] == "new" for c in json.loads(self.rex_state.read_text())["calls"]))

    def test_start_recovery_ambiguity_and_identity_refusals(self):
        self.runtime_fixture()
        transport = json.loads(self.rex_state.read_text())
        transport["fail_after_create"] = True
        self.rex_state.write_text(json.dumps(transport))
        result = subprocess.run([BINARY, "start"], env=self.env, capture_output=True, timeout=10)
        self.assertEqual((1, b"", f"jeeves: {ROOT / 'scripts/fixtures/rex.py'}: exit status 1: simulated transport error after creation; inspect before retrying\n".encode()), (result.returncode, result.stdout, result.stderr))
        self.assertEqual("launching", json.loads((self.state / "manager.json").read_text())["phase"])
        self.assertEqual("existing-unmanaged-claude", json.loads(self.run_cli("start"))["phase"])
        transport = json.loads(self.rex_state.read_text())
        for p in transport["processes"].values():
            p["foreground"]["argv0"] = "fish"
        self.rex_state.write_text(json.dumps(transport))
        receipt = json.loads((self.state / "manager.json").read_text())
        receipt.update(phase="launched", started_at=time.time())
        (self.state / "manager.json").write_text(json.dumps(receipt))
        self.run_cli("start", code=1)
        receipt["started_at"] = 1
        (self.state / "manager.json").write_text(json.dumps(receipt))
        new = json.loads(self.run_cli("start"))
        self.assertEqual(receipt["session_id"], new["session_id"])
        self.assertNotEqual(receipt["block_id"], new["block_id"])
        transport = json.loads(self.rex_state.read_text())
        transport["processes"][receipt["block_id"]]["foreground"]["argv0"] = "claude"
        self.rex_state.write_text(json.dumps(transport))
        self.run_cli("start", code=1)
        transport["sessions"]["duplicate"] = dict(label="Test coordination", windows=[])
        self.rex_state.write_text(json.dumps(transport))
        self.run_cli("status", "--json", code=1)

    def test_unsupported_agent_selection_has_no_runtime_effects(self):
        self.runtime_fixture()
        for role, program, message in (("deputy", "other", "unsupported agents.deputy.program"),
                                       ("manager", "other", "unsupported agents.manager.program"),
                                       ("worker", "other", "unsupported agents.worker.program")):
            with self.subTest(role=role, program=program):
                self.config["agents"] = {role: {"program": program}}
                self.save_config()
                result = subprocess.run([BINARY, "start"], env=self.env, capture_output=True, timeout=10)
                self.assertEqual(1, result.returncode)
                self.assertIn(message, result.stderr.decode())
                self.assertEqual(b"", result.stdout)
                self.assertEqual([], json.loads(self.rex_state.read_text())["calls"])
                self.assertEqual([], list(self.state.iterdir()))

    def test_start_preserves_payload_arguments_and_environment(self):
        self.runtime_fixture()
        self.config["agents"] = {"manager": {"model": "manager model 'quoted'"},
                                 "worker": {"program": "claude", "model": "worker/model"}}
        probe = self.root / "claude probe"
        probe.write_text('''#!/usr/bin/env python3
import os, sys
assert not any(k.startswith("PI_INTERCOM_") or k in ("PI_SESSION_ID", "PI_SESSION_FILE", "PI_PARENT_SESSION_ID", "CLAUDECODE", "JEEVES_DEPUTY") for k in os.environ)
assert os.environ["PATH"] == os.environ["EXPECTED_PATH"]
assert "--name" in sys.argv and "--append-system-prompt" in sys.argv
assert sys.argv[sys.argv.index("--model") + 1] == "manager model 'quoted'"
assert sys.argv[sys.argv.index("--effort") + 1] == "medium"
assert not any(x in sys.argv for x in ("--permission-mode", "--print", "--continue", "--resume"))
prompt = sys.argv[sys.argv.index("--append-system-prompt") + 1]
assert "Morgan" in prompt and "events --follow" in prompt and "{{" not in prompt
print("preserved")
''')
        probe.chmod(0o755)
        self.config["tools"]["claude"] = str(probe)
        self.save_config()
        transport = json.loads(self.rex_state.read_text())
        transport["execute_payload"] = True
        self.rex_state.write_text(json.dumps(transport))
        self.env["EXPECTED_PATH"] = self.env["PATH"]
        self.env["PI_INTERCOM_PARENT"] = "parent"
        self.run_cli("start")
        self.assertEqual("preserved\n", json.loads(self.rex_state.read_text())["payload_output"])
        args = next(c for c in json.loads(self.rex_state.read_text())["calls"] if c[0] == "new")
        settings = json.loads(args[args.index("--settings") + 1])
        command = settings["hooks"]["PreToolUse"][0]["hooks"][0]["command"]
        self.assertEqual({}, json.loads(subprocess.check_output(["/bin/sh", "-c", command],
                         input=b'{"tool_name":"Agent"}', env=self.env)))
        self.assertIn(b"manager agent B 1", self.run_cli("guard", "report"))
        self.assertFalse((self.root / ".claude").exists())

    def test_start_agy_preserves_payload_and_scrubs_antigravity_env(self):
        self.runtime_fixture()
        self.config["agents"] = {"manager": {"program": "agy"},
                                 "worker": {"program": "agy"}}
        probe = self.root / "agy probe"
        probe.write_text('''#!/usr/bin/env python3
import os, pathlib, sys
scrubbed = (
    "ANTIGRAVITY_AGENT", "ANTIGRAVITY_AGENTAPI_EXE", "ANTIGRAVITY_CONVERSATION_ID",
    "ANTIGRAVITY_CSRF_TOKEN", "ANTIGRAVITY_LS_ADDRESS", "ANTIGRAVITY_LS_VERSION",
    "ANTIGRAVITY_PROJECT_ID", "ANTIGRAVITY_SOURCE_METADATA", "ANTIGRAVITY_TRAJECTORY_ID",
    "PI_SESSION_ID", "CLAUDECODE", "JEEVES_DEPUTY",
)
assert not any(k in os.environ for k in scrubbed), f"leaked env: {[k for k in scrubbed if k in os.environ]}"
assert os.environ["ANTIGRAVITY_APP_DATA_DIR"] == os.environ["EXPECTED_APP_DATA"]
assert os.environ["PATH"] == os.environ["EXPECTED_PATH"]
assert sys.argv[sys.argv.index("--model") + 1] == "gemini-4-neon"
assert sys.argv[sys.argv.index("--effort") + 1] == "high"
assert sys.argv[sys.argv.index("--mode") + 1] == "auto"
assert "--dangerously-skip-permissions" not in sys.argv
assert "--append-system-prompt" not in sys.argv
assert "-i" in sys.argv
add_dirs = [sys.argv[i + 1] for i, a in enumerate(sys.argv) if a == "--add-dir"]
rules_dir = pathlib.Path(os.environ["EXPECTED_RULES_DIR"])
assert str(rules_dir) in add_dirs, add_dirs
rules = (rules_dir / "AGENTS.md").read_text()
assert "Morgan" in rules and "events --wait" in rules and "IsDaemon: true" in rules and "{{" not in rules
print("agy-preserved")
''')
        probe.chmod(0o755)
        self.config["tools"]["agy"] = str(probe)
        self.save_config()
        transport = json.loads(self.rex_state.read_text())
        transport["execute_payload"] = True
        self.rex_state.write_text(json.dumps(transport))
        self.env["EXPECTED_PATH"] = self.env["PATH"]
        self.env["EXPECTED_APP_DATA"] = str(self.root / "custom-agy-data")
        self.env["EXPECTED_RULES_DIR"] = str(self.state / "agy" / "manager")
        self.env["ANTIGRAVITY_APP_DATA_DIR"] = self.env["EXPECTED_APP_DATA"]
        self.env["ANTIGRAVITY_CONVERSATION_ID"] = "parent-conv-must-not-leak"
        self.env["ANTIGRAVITY_LS_ADDRESS"] = "127.0.0.1:99999"
        self.env["ANTIGRAVITY_CSRF_TOKEN"] = "secret-csrf"
        self.env["ANTIGRAVITY_AGENT"] = "1"
        self.run_cli("start")
        self.assertEqual("agy-preserved\n", json.loads(self.rex_state.read_text())["payload_output"])
        hooks = Path(self.env["EXPECTED_RULES_DIR"]) / ".agents/hooks.json"
        self.assertEqual(0o600, hooks.stat().st_mode & 0o777)
        command = json.loads(hooks.read_text())["jeeves-guard"]["PreToolUse"][0]["hooks"][0]["command"]
        self.config["guard_enforce"] = True
        self.save_config()
        decision = subprocess.check_output(["/bin/sh", "-c", command], env=self.env,
                                           input=b'{"toolCall":{"name":"swarm"}}')
        self.assertEqual("deny", json.loads(decision)["decision"])
        self.assertFalse((self.root / ".gemini").exists())

    def test_worker_brief_uses_recorded_launch(self):
        self.runtime_fixture()
        brief = self.run_cli("prompt", "show", "worker-brief").decode()
        self.assertIn("worker launch --name NAME --task ID --cwd PATH --brief FILE", brief)
        self.assertNotIn("uuidgen", brief)

    def test_worker_context_refuses_partial_and_remote_before_effects(self):
        for key in ("JEEVES_WORKER_NAME", "JEEVES_WORKER_SESSION_ID", "JEEVES_WORKER_PID"):
            for command in (("events",), ("intercom", "list")):
                for remote in (False, True):
                    with self.subTest(key=key, command=command, remote=remote):
                        env = dict(self.env, **{key: "partial"})
                        if remote:
                            env["JEEVES_HOST"] = "must-not-connect"
                        out = subprocess.run([BINARY, *command], env=env, capture_output=True, timeout=5)
                        self.assertEqual(1, out.returncode)
                        self.assertIn(b"must run on the owner host" if remote else b"worker intercom requires", out.stderr)
                        self.assertEqual([], list(self.state.iterdir()))

    def test_worker_events_isolate_cursor_and_exit_with_owner(self):
        owner = subprocess.Popen(["/bin/sleep", "60"])
        def stop_owner():
            if owner.poll() is None:
                owner.kill()
            owner.wait(timeout=5)
        self.addCleanup(stop_owner)
        session = "synthetic worker session"
        key = hashlib.sha256((str(self.home) + "\0" + session).encode()).hexdigest()[:16]
        worker = self.state / "workers" / key
        (worker / "intercom").mkdir(parents=True)
        (worker / "intercom/inbox.jsonl").write_bytes(b'{"worker":1}\n')
        (worker / "events.jsonl").write_bytes(b'{"not-worker-inbox":1}\n')
        (self.state / "events.jsonl").write_bytes(b'{"manager":1}\n')
        env = self.claim("synthetic", session, owner.pid)
        self.assertEqual(b'{"worker":1}\n', self.run_cli("events", env=env))
        self.assertEqual(b"", self.run_cli("events", env=env))
        self.assertFalse((self.state / "events-cursor.json").exists())
        monitor = subprocess.Popen([BINARY, "events", "--follow", "--poll", "60"], env=env,
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        def stop_monitor():
            if monitor.poll() is None:
                monitor.kill()
            monitor.communicate(timeout=5)
        self.addCleanup(stop_monitor)
        deadline = time.monotonic() + 5
        with (worker / "events.lock").open("r") as lock:
            while True:
                try:
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    fcntl.flock(lock, fcntl.LOCK_UN)
                except BlockingIOError:
                    break
                self.assertLess(time.monotonic(), deadline, "worker monitor did not acquire event lock")
                time.sleep(0.01)
        receipt = self.state / "workers/runs/synthetic.json"
        record = json.loads(receipt.read_text())
        record["generation"] += 1
        temp = receipt.with_suffix(".tmp")
        temp.write_text(json.dumps(record))
        temp.replace(receipt)
        _, err = monitor.communicate(timeout=5)
        self.assertEqual(0, monitor.returncode, err)
        self.assertIsNone(owner.poll())
        with subprocess.Popen([BINARY, "events", "--follow", "--poll", "0.1"], env=env,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, bufsize=0) as current:
            with (worker / "intercom/inbox.jsonl").open("ab") as stream:
                stream.write(b'{"worker":2}\n')
            self.assertTrue(select.select([current.stdout], [], [], 5)[0])
            self.assertEqual(b'{"worker":2}\n', current.stdout.readline())
            owner.terminate()
            owner.wait(timeout=5)
            _, err = current.communicate(timeout=5)
            self.assertEqual(0, current.returncode, err)
        self.assertEqual(b'{"manager":1}\n', self.run_cli("events"))

    def watch(self, n, env=None):
        self.assertEqual({"checks": n}, json.loads(self.run_cli("watch", "--checks", str(n), "--interval", "0", env=env)))
        rows = [json.loads(line) for line in self.run_cli("events", env=env).splitlines()]
        for row in rows:
            self.assertGreater(row.pop('enqueued_at'), 0)
        return rows

    def test_watch_emits_only_reported_task_changes(self):
        self.config["terminal"] = {"backend": "rex"}
        self.save_config()
        deputy = dict(self.env, JEEVES_DEPUTY="alpha")
        epic = dict(issue("epic"), issue_type="epic", labels=["jeeves:deputy:alpha"])
        task = issue("main.1", updated_at="2000-01-01T00:00:00Z")
        other = issue("main.2")
        delegated = issue("epic.1")
        legacy = [dict(issue("idle." + label), issue_type="epic", labels=["jeeves:" + label],
                       status="deferred", defer_until="2000-01-01T00:00:00Z")
                  for label in ("track", "drive")]
        self.seed(epics=legacy)
        self.assertEqual(dict(status="ok", workers=[], ready=[], active=[], inbox=[]),
                         json.loads(self.run_cli("tasks", "--json")))
        self.assertEqual([], self.watch(2))
        data = dict(epics=[epic, *legacy], ready=[delegated], active=[task, other])

        def event(*, ready=(), active=(), inbox=()):
            return dict(event="tasks", **{
                bucket: [dict(id=row["id"], title=row["title"]) for row in rows]
                for bucket, rows in dict(ready=ready, active=active, inbox=inbox).items()
            })

        self.seed(**data)
        self.assertEqual([event(active=[task, other])], self.watch(2))
        self.assertEqual([event(ready=[delegated])], self.watch(2, deputy))
        # Both processes restart after the other scope wrote its heartbeat.
        self.assertEqual([], self.watch(1))
        self.assertEqual([], self.watch(1, deputy))

        task.update(updated_at="2000-01-02T00:00:00Z", labels=["jeeves:needs-you"])
        legacy[0]["defer_until"] = "invalid"
        data["active"] = [other, task]
        self.seed(**data)
        self.assertEqual([], self.watch(1))

        task["title"] = "Renamed task"
        data["active"] = [task, other]
        self.seed(**data)
        self.assertEqual([event(active=[task, other])], self.watch(1))
        self.assertEqual([], self.watch(1, deputy))

        data.update(active=[other], ready=[delegated, task])
        self.seed(**data)
        self.assertEqual([event(ready=[task], active=[other])], self.watch(1))

        data["ready"] = [delegated]
        self.seed(**data)
        self.assertEqual([event(active=[other])], self.watch(1))

        data["active"] = []
        self.seed(**data)
        self.assertEqual([], self.watch(2))
        # The same work can return after a quiet empty snapshot, even across restart.
        for bucket, row in [("active", other), ("ready", task), ("inbox", task)]:
            with self.subTest(bucket=bucket):
                self.seed(**{bucket: [row]})
                self.assertEqual([event(**{bucket: [row]})], self.watch(2))
                self.seed()
                self.assertEqual([], self.watch(1))

    def test_watch_errors_preserve_last_tasks_and_lock(self):
        self.config["terminal"] = {"backend": "rex"}
        self.save_config()
        self.seed(ready=[issue("main.1")])
        self.assertEqual(["tasks"], [row["event"] for row in self.watch(1)])
        self.seed(fail=True)
        self.assertEqual(["task-check-error"] * 2, [row["event"] for row in self.watch(2)])
        h = json.loads((self.state / "heartbeat.json").read_text())
        self.assertIn("synthetic child error", h["error"])
        self.assertEqual(0o600, (self.state / "heartbeat.json").stat().st_mode & 0o777)
        self.seed(ready=[issue("main.1")])
        self.assertEqual([], self.watch(1))
        with (self.state / "watch.lock").open("r") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            self.run_cli("watch", "--checks", "1", code=1)

    def test_cancellation_reaps_child_and_releases_lock(self):
        self.seed(sleep=60)
        p = subprocess.Popen([BINARY, "watch", "--checks", "1"], env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.addCleanup(lambda: p.poll() is None and p.kill())
        pidfile = self.home / "child.pid"
        deadline = time.monotonic() + 5
        while not pidfile.exists() and time.monotonic() < deadline:
            time.sleep(0.01)
        self.assertTrue(pidfile.exists())
        pid = int(pidfile.read_text())
        p.terminate()
        _, err = p.communicate(timeout=5)
        self.assertEqual(1, p.returncode, err)
        self.assertIn(b"context canceled", err)
        with self.assertRaises(ProcessLookupError):
            os.kill(pid, 0)
        self.seed()
        self.run_cli("watch", "--checks", "1")

    def test_child_deadline_includes_wait_after_closed_pipes(self):
        self.seed(sleep=60, close_pipes=True)
        begin = time.monotonic()
        result = subprocess.run([BINARY, "tasks", "--json"], env=self.env, capture_output=True, timeout=35)
        self.assertEqual(1, result.returncode)
        self.assertIn(b"deadline exceeded", result.stdout)
        self.assertLess(time.monotonic() - begin, 34)
        pid = int((self.home / "child.pid").read_text())
        with self.assertRaises(ProcessLookupError):
            os.kill(pid, 0)


if __name__ == "__main__":
    unittest.main()
