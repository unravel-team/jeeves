#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
"""Validate release assets, including installation through the packaged core."""
import argparse
import gzip
import hashlib
import json
import os
from pathlib import Path
import platform
import runpy
import shutil
import struct
import subprocess
import tarfile
import tempfile

from plugin_consent_fixture import github_release

ROOT = Path(__file__).resolve().parents[1]


def verify_version_gate(root):
    gate = runpy.run_path(str(ROOT/'scripts/package-release.py'))['check_versions']
    root.mkdir()
    for path in ('src/plugin_release.zig', 'plugins/spring_cleaning/.claude-plugin/plugin.json', 'plugins/session_learning/.claude-plugin/plugin.json'):
        (root/path).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(ROOT/path, root/path)
    def git(*args):
        subprocess.run(['git', *args], cwd=root, check=True, capture_output=True)
    git('init')
    git('add', '.')
    git('-c', 'user.name=fixture', '-c', 'user.email=fixture@example.invalid',
        '-c', 'commit.gpgSign=false', 'commit', '-m', 'fixture')
    plugin = 'spring_cleaning'
    version = json.loads((root/f'plugins/{plugin}/.claude-plugin/plugin.json').read_bytes())['version']
    git('-c', 'tag.gpgSign=false', 'tag', f'{plugin}-v{version}')
    gate(root)
    common = root/'plugins/common'
    common.mkdir()
    (common/'helper.zig').touch()
    try:
        gate(root)
    except ValueError as exc:
        assert 'tagged inputs changed' in str(exc)
    else:
        raise AssertionError('packaging accepted new shared code for a tagged plugin')


def inspect(dest, name, entry, assets):
    archive = dest / name
    digest = hashlib.sha256(archive.read_bytes()).hexdigest()
    assert (dest/'SHA256SUMS').read_bytes() == f'{digest}  {name}\n'.encode()
    forbidden = {b'/' + b'Users/', b'jeeves-build-', os.fsencode(Path.home())}
    for account in (os.environ.get('USER'), Path.home().name):
        if account:
            forbidden.add(os.fsencode(account))
    raw = gzip.decompress(archive.read_bytes())
    assert not any(word in raw for word in forbidden), f'builder information in {name}'
    with tarfile.open(archive, 'r:gz') as tar:
        assert sorted(tar.getnames()) == sorted([entry, *assets]), tar.getnames()
        for member in tar.getmembers():
            assert member.isfile() and member.mode == (0o755 if member.name == entry else 0o644)
        for member, source in assets.items():
            assert tar.extractfile(member).read() == source.read_bytes(), member
        data = tar.extractfile(entry).read()
    assert struct.unpack('<II', data[:8]) == (0xFEEDFACF, 0x0100000C), 'not arm64 Mach-O'
    print(f'{entry}: {len(data)} bytes')
    return archive, digest, data


def verify(dest, home):
    version = subprocess.check_output([ROOT/'scripts/release.sh', 'build-version'], cwd=ROOT, text=True).strip()
    _, _, data = inspect(dest, f'jeeves-{version}-darwin_arm64.tar.gz', 'jeeves',
                         {p: ROOT/p for p in ('LICENSE', 'NOTICE')})
    native = platform.system() == 'Darwin' and platform.machine() == 'arm64'
    binary = home/'jeeves'
    env = dict(HOME=str(home), PATH='/usr/bin:/bin', JEEVES_NO_UPDATE_CHECK='1')
    if native:
        binary.write_bytes(data)
        binary.chmod(0o755)
        assert subprocess.check_output([binary, '--version'], env=env) == f'jeeves {version}\n'.encode()
        subprocess.run(['python3', ROOT/'scripts/test-update-notice.py', binary], check=True)
        assert b'Run Jeeves with a selected home' in subprocess.check_output([binary, 'skill', 'show', 'instance-guide'], env=env)
    for plugin in ('spring_cleaning', 'session_learning'):
        root = ROOT/'plugins'/plugin
        manifest = json.loads((root/'.claude-plugin/plugin.json').read_bytes())
        v = manifest['version']
        side = json.loads((root/'.jeeves-plugin/plugin.json').read_bytes())
        assets = ['.claude-plugin/plugin.json', '.jeeves-plugin/plugin.json',
                  'skills/spring-clean/SKILL.md' if plugin == 'spring_cleaning' else 'prompts/review.md']
        archive, digest, _ = inspect(dest/f'{plugin}-v{v}', f'{plugin}-{v}-darwin_arm64.tar.gz',
                                     side['entry'], {p: root/p for p in assets})
        if native:
            github_release(home, env, 'unravel-team/jeeves', f'{plugin}-v{v}', archive)
            rc = json.loads(subprocess.check_output([binary, 'plugin', 'install', plugin, '--json'], env=env, start_new_session=True))
            assert (rc['id'], rc['version'], rc['digest']) == (plugin, v, digest)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--assets', type=Path, help='validate existing assets instead of building in a temporary directory')
    dest = parser.parse_args().assets
    with tempfile.TemporaryDirectory() as tmp:
        home = Path(tmp).resolve()
        verify_version_gate(home/'fixture')
        if dest is None:
            dest = home/'release'
            subprocess.run([ROOT/'scripts/package-release.py', '--output', dest], check=True)
        verify(dest, home)
    print('Release archive contracts passed')
