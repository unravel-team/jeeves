#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
"""Exercise the detached release check against a deliberately blocked local transport."""
from pathlib import Path
import os
import subprocess
import sys
import tempfile
import time


def wait_for(predicate):
    deadline = time.monotonic() + 8
    while not predicate():
        assert time.monotonic() < deadline, 'timed out waiting for detached check'
        time.sleep(0.02)


cli = Path(sys.argv[1]).resolve()
with tempfile.TemporaryDirectory() as tmp:
    home = Path(tmp)
    tools = home / 'tools'
    tools.mkdir()
    for name in ('awk', 'jq', 'uname'):
        (tools / name).symlink_to('/usr/bin/' + name)
    fake = tools / 'curl'
    fake.write_text('''#!/bin/sh
printf 'lookup\\n' >> "$HOME/log"
while [ ! -f "$HOME/ready" ]; do /bin/sleep 0.02; done
printf '%s' '[{"tag_name":"v999.0.0","prerelease":false,"draft":false}]'
''')
    fake.chmod(0o755)
    env = dict(HOME=tmp, PATH=str(tools), JEEVES_HOME=str(home / 'absent'))
    def run(*args, **overrides):
        return subprocess.run([cli, *args], cwd=home, env=env | overrides, capture_output=True, timeout=5)
    try:
        run('tasks', JEEVES_NO_UPDATE_CHECK='1')
        run('tasks', '--json')
        run('--version')
        run('--help')
        run('skill', 'show', 'instance-guide')
        assert not (home / '.cache').exists()
        # tasks returns even though the detached fake curl cannot finish yet.
        run('tasks')
        wait_for((home / 'log').exists)
        for _ in range(4):
            run('tasks')
    finally:
        (home / 'ready').touch()
    cache = next((home / '.cache/jeeves').glob('release-check-*'))
    wait_for(lambda: cache.read_bytes() == b'v999.0.0')
    assert b'Run: jeeves update' in run('tasks').stderr
    for args in [('tasks', '--json'), ('--version',), ('--help',), ('watch', '--help'), ('events', '--help'), ('projects-watch', '--help'), ('intercom', '--help')]:
        p = run(*args)
        assert b'Run: jeeves update' not in p.stderr + p.stdout
    assert b'Run: jeeves update' not in run('tasks', JEEVES_NO_UPDATE_CHECK='1').stderr
    assert (home / 'log').read_text().splitlines() == ['lookup']
    os.utime(cache, (time.time() - 86401,) * 2)
    run('tasks')
    wait_for(lambda: (home / 'log').read_text().splitlines() == ['lookup', 'lookup'] and cache.read_bytes() == b'v999.0.0')
print('Detached update check, 24-hour cache, and notice suppression passed')
