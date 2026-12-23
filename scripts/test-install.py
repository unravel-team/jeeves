#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
"""Installer boundary: fake transport/platform, real hashes, archives and replacement.

Owns release admission and filesystem effects, which CLI tests cannot reach.
Wrong asset selection, failed admission replacing an old binary, or extra setup
writes fail here. No production injection hook or inherited gh is needed.
"""
from pathlib import Path
import hashlib
import json
import shlex
import os
import shutil
import subprocess
import sys
import tarfile
import tempfile
import select
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
BINARY = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT/'zig-out/bin/jeeves'
del sys.argv[1:]
SCRATCH = ROOT / ".agents/plans/installer-tests"
TAG = "v2.0.123"

FAKE_CURL = r'''#!/bin/sh
set -eu
printf '%s\n' "$*" >> "$TEST_LOG"
[ "$TEST_FAULT" != private ] || exit 22
while [ "$1" != -o ]; do shift; done
dest=$2
shift 2
case "$*" in
  *'https://api.github.com/repos/unravel-team/jeeves/releases?per_page=100&page=1')
    [ "$TEST_FAULT" != no-release ]
    tag=v2.0.123
    if [ -f "$HOME/latest" ]; then read -r tag < "$HOME/latest"; fi
    printf '[{"tag_name":"spring_cleaning-v1.0.0","draft":false,"prerelease":false},{"tag_name":"%s","draft":false,"prerelease":false},{"tag_name":"v99.0.0","draft":true,"prerelease":false},{"tag_name":"v0.0.0","draft":false,"prerelease":false}]' "$tag" ;;
  https://api.github.com/repos/unravel-team/jeeves/releases/tags/v2.0.123)
    cat "$HOME/metadata.json" ;;
  https://github.com/unravel-team/jeeves/releases/download/v2.0.123/*)
    while [ -f "$HOME/pause-download" ]; do /bin/sleep 0.05; done
    [ "$TEST_FAULT" != download-failed ]
    file=${1##*/}
    cp "$TEST_ASSETS/$file" "$dest"
    case "$file:$TEST_FAULT" in
      *.gz:bad-hash) printf broken > "$dest" ;;
      SHA256SUMS:missing-checksum) : > "$dest" ;;
      SHA256SUMS:duplicate-checksum) while IFS= read -r line; do printf '%s\n' "$line" >> "$dest"; done < "$TEST_ASSETS/$file" ;;
      SHA256SUMS:invalid-checksum) awk '{print "invalid  " $2}' "$TEST_ASSETS/$file" > "$dest" ;;
    esac ;;
  *) exit 1 ;;
esac
'''


def executable(path, text):
    path.write_text(text)
    path.chmod(0o755)


class ReleaseInstaller(unittest.TestCase):
    def test_installation_contracts(self):
        SCRATCH.mkdir(parents=True, exist_ok=True)
        data = BINARY.read_bytes()
        with tempfile.TemporaryDirectory(prefix="installer-", dir=SCRATCH) as directory:
            base = Path(directory)
            assets = base / "assets"
            assets.mkdir()
            name = "jeeves-2.0.123-darwin_arm64.tar.gz"
            with tarfile.open(assets / name, "w:gz") as archive:
                archive.add(BINARY, arcname="jeeves")
                for doc in ("LICENSE", "NOTICE"):
                    archive.add(ROOT / doc, arcname=doc)
            (assets / "SHA256SUMS").write_text(f"{hashlib.sha256((assets / name).read_bytes()).hexdigest()}  {name}\n")
            cases = [
                dict(name="mac-arm-shasum", arch="arm64", hash_tool="shasum"),
                dict(name="fresh-install", arch="arm64", fresh=True),
                dict(name="private-release", fault="private", fresh=True),
                dict(name="mac-intel-refused", arch="x86_64", message="Intel macOS and Linux"),
                dict(name="mac-arm-pinned", tag=TAG),
                dict(name="mac-arm-on-path", on_path=True),
                dict(name="bad-hash", fault="bad-hash", message="SHA-256 mismatch"),
                dict(name="missing-checksum", fault="missing-checksum", message="Missing or duplicate checksum"),
                dict(name="duplicate-checksum", fault="duplicate-checksum", message="Missing or duplicate checksum"),
                dict(name="invalid-checksum", fault="invalid-checksum", message="Invalid SHA-256 checksum"),
                dict(name="missing-curl", fault="missing-curl", message="gh auth login"),
                dict(name="no-release", fault="no-release", message="Cannot find the latest release"),
                dict(name="download-failed", fault="download-failed", message="Cannot download"),
                dict(name="linux-arm-no-gh", system="Linux", arch="aarch64", fault="missing-curl", message="Intel macOS and Linux"),
                dict(name="linux-amd64-logged-out", system="Linux", arch="amd64", fault="logged-out", message="Intel macOS and Linux"),
                dict(name="unsupported-os", system="FreeBSD", message="Intel macOS and Linux"),
                dict(name="unsupported-arch", arch="riscv64", message="Intel macOS and Linux"),
                dict(name="tag-traversal", tag="v2.0.123/../../other", message="three numeric parts"),
                dict(name="tag-missing-part", tag="v0.4", message="Expected a release tag"),
                dict(name="tag-empty-part", tag="v0..123", message="Expected a release tag"),
            ]
            for case in cases:
                with self.subTest(case["name"]):
                    self.exercise_case(base, assets, data, case)

    def exercise_case(self, base, assets, data, case):
        home = base / case["name"]
        tools = home / "tools"
        tools.mkdir(parents=True)
        # An allowlisted PATH cannot fall through to a real gh or host setup tool.
        for name in ("cat", "cp", "rm", "mkdir", "chmod", "mv", "tar", "mktemp", "awk", "gzip", "jq"):
            tool = shutil.which(name)
            self.assertIsNotNone(tool, name)
            (tools / name).symlink_to(tool)
        hash_tool = case.get("hash_tool", "sha256sum")
        tool = shutil.which(hash_tool)
        if not tool:
            hash_tool = "shasum" if hash_tool == "sha256sum" else "sha256sum"
            tool = shutil.which(hash_tool)
        self.assertIsNotNone(tool, "SHA-256 tool required for installer tests")
        (tools / hash_tool).symlink_to(tool)
        if case.get("fault") != "missing-curl":
            executable(tools / "curl", FAKE_CURL)
        if case.get("fault") == "private":
            executable(tools / "gh", '''#!/bin/sh
set -eu
printf '%s\\n' "$*" >> "$TEST_LOG"
case "$*" in
    'api --paginate repos/unravel-team/jeeves/releases?per_page=100 --jq .[] | select(.draft == false and .prerelease == false) | .tag_name') echo v2.0.123 ;;
    'api repos/unravel-team/jeeves/releases/tags/v2.0.123') cat "$HOME/metadata.json" ;;
    'api repos/unravel-team/jeeves/releases/tags/v2.0.123 --jq .assets[] | select(.name == "jeeves-2.0.123-darwin_arm64.tar.gz") | .id') echo 17 ;;
    'api repos/unravel-team/jeeves/releases/tags/v2.0.123 --jq .assets[] | select(.name == "SHA256SUMS") | .id') echo 18 ;;
    'api -H Accept: application/octet-stream repos/unravel-team/jeeves/releases/assets/17')
        while [ -f "$HOME/pause-download" ]; do /bin/sleep 0.05; done
        cat "$TEST_ASSETS/jeeves-2.0.123-darwin_arm64.tar.gz" ;;
    'api -H Accept: application/octet-stream repos/unravel-team/jeeves/releases/assets/18') cat "$TEST_ASSETS/SHA256SUMS" ;;
    *) exit 1 ;;
esac
''')
        executable(tools / "uname", '#!/bin/sh\ncase $1 in -s) printf "%s\\n" "$TEST_OS" ;; -m) printf "%s\\n" "$TEST_ARCH" ;; *) exit 1 ;; esac\n')
        installed = home / ".local/bin/jeeves"
        original = b"original executable\n"
        if not case.get("fresh"):
            installed.parent.mkdir(parents=True)
            installed.write_bytes(original)
            installed.chmod(0o755)
        system, arch = case.get("system", "Darwin"), case.get("arch", "arm64")
        env = dict(HOME=str(home), TMPDIR=str(home), PATH=str(tools), TEST_OS=system,
                   TEST_ARCH=arch, TEST_ASSETS=str(assets), TEST_FAULT=case.get("fault", ""),
                   TEST_LOG=str(home / "transport.log"))
        if case.get("on_path"):
            env["PATH"] += os.pathsep + str(installed.parent)
        args = [str(ROOT / "install.sh")]
        if case.get("tag"):
            args.append(case["tag"])

        def run():
            return subprocess.run(args, env=env, cwd=home, capture_output=True, text=True, timeout=20)

        result = run()
        output = result.stdout + result.stderr
        if case.get("message"):
            self.assertNotEqual(result.returncode, 0, output)
            self.assertIn(case["message"], output)
            self.assertEqual(installed.read_bytes(), original, "failed admission replaced the executable")
            if system != "Darwin" or arch not in ("arm64", "aarch64"):
                self.assertFalse((home / "transport.log").exists(), "unsupported platform contacted GitHub")
        else:
            self.assertEqual(result.returncode, 0, output)
            self.assertIn(f"Installed {TAG}", output)
            self.assertEqual("not on PATH" in output, not case.get("on_path", False))
            self.assertEqual(installed.read_bytes(), data)
            self.assertEqual(installed.stat().st_mode & 0o777, 0o755)
            log = (home / "transport.log").read_text()
            self.assertIn("jeeves-2.0.123-darwin_arm64.tar.gz", log)
            self.assertEqual("/releases?per_page=100" in log, "tag" not in case)
            # Native bytes under fake platform reports do not prove foreign execution.
            guide = subprocess.run([str(installed), "skill", "show", "instance-guide"],
                                   env=env, cwd=home, capture_output=True, timeout=20)
            self.assertEqual(guide.returncode, 0, guide.stderr)
            self.assertIn(b"Run Jeeves with a selected home", guide.stdout)
            version = subprocess.check_output([installed, "--version"], env=env, cwd=home)
            self.assertTrue(version.startswith(b"jeeves 2.0."), version)
            if case["name"] in ("private-release", "fresh-install"):
                # The updater forwards only GitHub's environment. Put fixture
                # details in the fake programs, not in the production allowlist.
                for tool in ("curl", "gh", "uname"):
                    fake = tools / tool
                    if fake.exists():
                        script = fake.read_text().split("\n", 1)[1]
                        exports = "".join(f"export {k}={shlex.quote(v)}\n" for k, v in env.items() if k.startswith("TEST_"))
                        executable(fake, "#!/bin/sh\n" + exports + script)
                with tempfile.TemporaryDirectory(dir=home) as active:
                    cli = Path(active) / "jeeves"
                    shutil.copy2(installed, cli)
                    def update(*args):
                        return subprocess.run([cli, "update", *args], cwd=home, env=env, capture_output=True, text=True, timeout=20)
                    notes = '## Changes\n\n- Show "release notes".'
                    metadata = home / "metadata.json"
                    metadata.write_text(json.dumps({"body": f" \r\n{notes}\n\t"}))
                    root = Path(active)
                    env = dict(env, JEEVES_HOME=str(root / "instance"), XDG_CONFIG_HOME=str(root / "settings"))
                    config = root / "instance/config"
                    config.mkdir(parents=True)
                    (config / "jeeves.json").write_text(json.dumps({"state_dir": str(root / "state")}))
                    wiring = root / "settings/rex/init.lua"
                    check = update("--check", "--json")
                    self.assertFalse(wiring.exists())
                    self.assertEqual(check.returncode, 0, check.stderr)
                    info = json.loads(check.stdout)
                    self.assertEqual(info["target"], TAG)
                    self.assertIsNone(info["release_notes"])
                    check_text = update("--check")
                    self.assertEqual(check_text.returncode, 0, check_text.stderr)
                    self.assertIn("Nothing installed.", check_text.stdout)
                    self.assertNotIn("Release notes", check_text.stdout)
                    self.assertNotIn(notes, check_text.stdout)
                    legacy = cli.parent / "jeeves-session-learning"
                    legacy.write_bytes(b"operator file")
                    # The numbered build in the default suite upgrades to TAG.
                    # Private installs exercise the explicitly requested tag.
                    implicit = case["name"] == "fresh-install" and info["current"] == "2.0.122"
                    pause = home / "pause-download"
                    pause.touch()
                    with subprocess.Popen([cli, "update", *([] if implicit else [TAG])], cwd=home, env=env,
                                          stdout=subprocess.PIPE, stderr=subprocess.PIPE) as proc:
                        live = b""
                        deadline = time.monotonic() + 5
                        try:
                            while b"Downloading jeeves-" not in live:
                                ready, _, _ = select.select([proc.stderr], [], [], max(0, deadline - time.monotonic()))
                                self.assertTrue(ready, f"no live download progress: {live!r}")
                                chunk = os.read(proc.stderr.fileno(), 4096)
                                self.assertTrue(chunk, live)
                                live += chunk
                        finally:
                            pause.unlink()
                        stdout, remaining = proc.communicate(timeout=20)
                    progress = (live + remaining).decode()
                    self.assertIn("no local Rex server", progress)
                    self.assertIn("org.jeeves.cockpit", wiring.read_text())
                    self.assertTrue((root / "state/rex/bridge.lua").is_file())
                    self.assertEqual(proc.returncode, 0, progress)
                    self.assertIn(str(legacy), progress)
                    self.assertEqual(legacy.read_bytes(), b"operator file")
                    for stage in ("Verifying", "Installing", "Fetching release notes"):
                        self.assertIn(stage, progress)
                    if case["name"] == "private-release":
                        self.assertIn("gh api", check_text.stderr)
                        self.assertIn("gh api", progress)
                    self.assertTrue(stdout.decode().endswith(f"Installed jeeves.\n\nRelease notes ({TAG}):\n{notes}\n"), (stdout, progress))
                    self.assertEqual(cli.read_bytes(), data)
                    if case["name"] == "fresh-install":
                        for payload, flags, expected in [
                            ({"body": f"  {notes}\n"}, ["--json"], notes),
                            ({"body": None}, ["--json"], None),
                            ({"body": " \t\n"}, [], None),
                            ({}, [], None),
                            (None, [], None),  # unavailable metadata
                        ]:
                            with self.subTest(payload=payload):
                                if payload is None:
                                    metadata.unlink()
                                else:
                                    metadata.write_text(json.dumps(payload))
                                p = update(TAG, *flags)
                                self.assertEqual(p.returncode, 0, p.stderr)
                                if flags:
                                    obj = json.loads(p.stdout)
                                    self.assertTrue(obj["installed"])
                                    self.assertEqual(obj["release_notes"], expected)
                                else:
                                    self.assertIn("Installed jeeves.", p.stdout)
                                    self.assertNotIn("Release notes", p.stdout)
                    if case["name"] == "fresh-install" and "unknown" not in info["current"]:
                        metadata.write_text(json.dumps({"body": notes}))
                        before = cli.stat().st_ino
                        for tag in (f"v{info['current']}", "v0.0.0"):
                            (home / "latest").write_text(tag + "\n")
                            latest = update()
                            self.assertEqual(latest.returncode, 0, latest.stderr)
                            self.assertIn("Nothing installed.", latest.stdout)
                            self.assertNotIn("Release notes", latest.stdout)
                            self.assertNotIn(notes, latest.stdout)
                            self.assertEqual(cli.stat().st_ino, before)
                        (home / "latest").unlink()
                    if case["name"] == "fresh-install":
                        for flags in ([], ["--json"]):
                            failed = update("v0.0.1", *flags)
                            self.assertEqual(failed.returncode, 1)
                            diagnostic = json.loads(failed.stdout)["message"] if flags else failed.stderr
                            self.assertIn("Cannot download", diagnostic)
                    metadata.unlink(missing_ok=True)
            repeat = run()
            self.assertEqual(repeat.returncode, 0, repeat.stdout + repeat.stderr)
        self.assertEqual(list(home.glob("jeeves-install.*")), [])
        self.assertEqual(list(home.glob(".local/bin/.jeeves.*")), [])
        # Only tools, the transport log, and the single installed binary are allowed.
        files = {str(p.relative_to(home)) for p in home.rglob("*") if p.is_file() or p.is_symlink()}
        allowed = {str(p.relative_to(home)) for p in tools.iterdir()} | {"transport.log"} | {".local/bin/jeeves"}
        self.assertFalse(files - allowed, f"unexpected setup writes: {files - allowed}")


if __name__ == "__main__":
    unittest.main()
