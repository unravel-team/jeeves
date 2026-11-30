#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
"""Validate actual archive admission, platform bytes, and installed-free metadata."""
from pathlib import Path
import gzip
import hashlib
import os
import platform
import struct
import subprocess
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[1]
version = subprocess.check_output([str(ROOT / "scripts/release.sh"), "build-version"], cwd=ROOT, text=True).strip()
lines = (ROOT / "dist/SHA256SUMS").read_text().splitlines()
expected = {f"jeeves_{version}_darwin_{arch}.tar.gz": cpu for arch, cpu in (("arm64", 0x0100000C), ("amd64", 0x01000007))}
assert len(lines) == len(expected), "one checksum per platform required"
seen = set()
for line in lines:
    digest, name = line.split("  ")
    assert name in expected and name not in seen
    seen.add(name)
    archive = ROOT / "dist" / name
    assert hashlib.sha256(archive.read_bytes()).hexdigest() == digest
    forbidden = {b"/" + b"Users/", b"jeeves-build-", os.fsencode(Path.home())}
    for account in (os.environ.get("USER"), Path.home().name):
        if account:
            forbidden.add(os.fsencode(account))
    # Scan the raw tar stream, including headers, extensions and all payloads.
    raw = gzip.decompress(archive.read_bytes())
    assert not any(word in raw for word in forbidden), f"builder information in {name}"
    with tarfile.open(archive, "r:gz") as tar:
        members = tar.getmembers()
        assert len(members) == 5 and {member.name for member in members} == {"jeeves", "jeeves-spring-clean", "jeeves-session-learning", "LICENSE", "NOTICE"}
        assert tar.extractfile("NOTICE").read() == (ROOT / "NOTICE").read_bytes()
        binary, license = tar.getmember("jeeves"), tar.getmember("LICENSE")
        assert binary.isfile() and binary.mode == 0o755
        for helper_name in ("jeeves-spring-clean", "jeeves-session-learning"):
            helper = tar.getmember(helper_name)
            assert helper.isfile() and helper.mode == 0o755
            assert struct.unpack("<II", tar.extractfile(helper).read(8)) == (0xFEEDFACF, expected[name])
        assert license.isfile() and license.mode == 0o644
        assert tar.extractfile(license).read() == (ROOT / "LICENSE").read_bytes(), "wrong license bytes"
        data = tar.extractfile(binary).read()
    assert struct.unpack("<II", data[:8]) == (0xFEEDFACF, expected[name]), "wrong Mach-O architecture"
    native = 0x0100000C if platform.machine() == "arm64" else 0x01000007
    if platform.system() == "Darwin" and expected[name] == native:
        with tempfile.TemporaryDirectory(prefix="release-", dir=ROOT / ".agents/plans/tmp") as tmp:
            binary = Path(tmp) / "jeeves"
            binary.write_bytes(data)
            binary.chmod(0o755)
            env = dict(os.environ, HOME=tmp, PATH="", JEEVES_HOME="/nonexistent", JEEVES_HOST="")
            result = subprocess.run([str(binary), "--version"], cwd=tmp, env=env, capture_output=True, check=True)
            assert result.stdout == f"jeeves {version}\n".encode() and result.stderr == b""
            guide = subprocess.check_output([str(binary), "skill", "show", "instance-guide"], cwd=tmp, env=env)
            assert b"Run Jeeves with a selected home" in guide
print("release archive, checksum, architecture and embedded metadata contracts passed")
