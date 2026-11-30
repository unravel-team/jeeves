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
import io
import os
import shutil
import subprocess
import sys
import tarfile
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
BINARY = Path(sys.argv.pop(1)).resolve()
SCRATCH = ROOT / ".agents/plans/pwfw42-publish-prep"
TAG = "v0.4.123"

FAKE_GH = r'''#!/bin/sh
set -eu
printf '%s\n' "$*" >> "$TEST_LOG"
case "$*" in
    'auth status --hostname github.com')
        [ "$TEST_FAULT" != logged-out ] ;;
    'release view --repo unravel-team/jeeves --json tagName --jq .tagName')
        [ "$TEST_FAULT" != no-release ]
        printf 'v0.4.123\n' ;;
    'release download v0.4.123 --repo unravel-team/jeeves --pattern '* )
        [ "$TEST_FAULT" != download-failed ]
        [ "$#" -eq 11 ]
        [ "$8" = --pattern ] && [ "$9" = SHA256SUMS ] && [ "${10}" = --dir ]
        cp "$TEST_ASSETS/$7" "$TEST_ASSETS/SHA256SUMS" "${11}/"
        case $TEST_FAULT in
            bad-hash) printf 'broken archive' > "${11}/$7" ;;
            missing-checksum) printf '' > "${11}/SHA256SUMS" ;;
            duplicate-checksum)
                while IFS= read -r line; do printf '%s\n' "$line" >> "${11}/SHA256SUMS"; done < "$TEST_ASSETS/SHA256SUMS" ;;
            invalid-checksum) printf 'invalid  %s\n' "$7" > "${11}/SHA256SUMS" ;;
        esac ;;
    *) printf 'Unexpected gh invocation: %s\n' "$*" >&2; exit 1 ;;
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
            sums = []
            for arch in ("arm64", "amd64"):
                name = f"jeeves_0.4.123_darwin_{arch}.tar.gz"
                with tarfile.open(assets / name, "w:gz") as archive:
                    member = tarfile.TarInfo("jeeves")
                    member.mode, member.size = 0o755, len(data)
                    archive.addfile(member, io.BytesIO(data))
                    archive.add(ROOT / "LICENSE", arcname="LICENSE")
                sums.append(f"{hashlib.sha256((assets / name).read_bytes()).hexdigest()}  {name}\n")
            (assets / "SHA256SUMS").write_text("".join(sums))
            cases = [
                dict(name="mac-arm-shasum", arch="arm64", hash_tool="shasum"),
                dict(name="fresh-install", arch="arm64", fresh=True),
                dict(name="mac-intel-pinned", tag=TAG),
                dict(name="mac-intel-on-path", on_path=True),
                dict(name="bad-hash", fault="bad-hash", message="SHA-256 mismatch"),
                dict(name="missing-checksum", fault="missing-checksum", message="Missing or duplicate checksum"),
                dict(name="duplicate-checksum", fault="duplicate-checksum", message="Missing or duplicate checksum"),
                dict(name="invalid-checksum", fault="invalid-checksum", message="Invalid SHA-256 checksum"),
                dict(name="missing-gh", fault="missing-gh", message="GitHub CLI (gh) is required"),
                dict(name="logged-out", fault="logged-out", message="Run gh auth login"),
                dict(name="no-release", fault="no-release", message="Cannot find the latest release"),
                dict(name="download-failed", fault="download-failed", message="Cannot download"),
                dict(name="linux-arm-no-gh", system="Linux", arch="aarch64", fault="missing-gh", message="Jeeves supports macOS only"),
                dict(name="linux-amd64-logged-out", system="Linux", arch="amd64", fault="logged-out", message="Jeeves supports macOS only"),
                dict(name="unsupported-os", system="FreeBSD", message="Jeeves supports macOS only"),
                dict(name="unsupported-arch", arch="riscv64", message="Supported architectures"),
                dict(name="tag-traversal", tag="v0.4.123/../../other", message="three numeric parts"),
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
        for name in ("cp", "rm", "mkdir", "chmod", "mv", "tar", "mktemp", "awk", "gzip"):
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
        if case.get("fault") != "missing-gh":
            executable(tools / "gh", FAKE_GH)
        executable(tools / "uname", '#!/bin/sh\ncase $1 in -s) printf "%s\\n" "$TEST_OS" ;; -m) printf "%s\\n" "$TEST_ARCH" ;; *) exit 1 ;; esac\n')
        installed = home / ".local/bin/jeeves"
        original = b"original executable\n"
        if not case.get("fresh"):
            installed.parent.mkdir(parents=True)
            installed.write_bytes(original)
            installed.chmod(0o755)
        system, arch = case.get("system", "Darwin"), case.get("arch", "x86_64")
        env = dict(HOME=str(home), TMPDIR=str(home), PATH=str(tools), TEST_OS=system,
                   TEST_ARCH=arch, TEST_ASSETS=str(assets), TEST_FAULT=case.get("fault", ""),
                   TEST_LOG=str(home / "gh.log"))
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
            if system != "Darwin":
                self.assertFalse((home / "gh.log").exists(), "unsupported platform contacted GitHub")
        else:
            self.assertEqual(result.returncode, 0, output)
            self.assertIn(f"Installed {TAG}", output)
            self.assertEqual("not on PATH" in output, not case.get("on_path", False))
            self.assertEqual(installed.read_bytes(), data)
            self.assertEqual(installed.stat().st_mode & 0o777, 0o755)
            log = (home / "gh.log").read_text()
            platform_arch = "arm64" if arch in ("arm64", "aarch64") else "amd64"
            self.assertIn(f"jeeves_0.4.123_darwin_{platform_arch}.tar.gz", log)
            self.assertEqual("release view" in log, "tag" not in case)
            # Native bytes under fake platform reports do not prove foreign execution.
            guide = subprocess.run([str(installed), "skill", "show", "instance-guide"],
                                   env=env, cwd=home, capture_output=True, timeout=20)
            self.assertEqual(guide.returncode, 0, guide.stderr)
            self.assertIn(b"Run Jeeves with a selected home", guide.stdout)
            repeat = run()
            self.assertEqual(repeat.returncode, 0, repeat.stdout + repeat.stderr)
        self.assertEqual(list(home.glob("jeeves-install.*")), [])
        self.assertEqual(list(home.glob(".local/bin/.jeeves.*")), [])
        # Only tools, the transport log, and the single installed binary are allowed.
        files = {str(p.relative_to(home)) for p in home.rglob("*") if p.is_file() or p.is_symlink()}
        allowed = {str(p.relative_to(home)) for p in tools.iterdir()} | {"gh.log", ".local/bin/jeeves"}
        self.assertFalse(files - allowed, f"unexpected setup writes: {files - allowed}")


if __name__ == "__main__":
    unittest.main()
