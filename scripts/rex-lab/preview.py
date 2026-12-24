# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
"""Provide terminal size, keystrokes and timer events to the offline Lua host."""
import os
from pathlib import Path
import select
import subprocess
import sys
import termios
import time
import tty


def preview():
    root = Path(__file__).resolve().parents[2]
    cmd = ['lua', 'scripts/rex-lab/terminal.lua']
    if not (sys.stdin.isatty() and sys.stdout.isatty()):
        return subprocess.call(cmd, cwd=root)
    fd = sys.stdin.fileno()
    saved = termios.tcgetattr(fd)
    try:
        tty.setcbreak(fd)
        print('\033[?1049h\033[?25l', end='', flush=True)
        with subprocess.Popen(cmd + ['--stream'], cwd=root, stdin=subprocess.PIPE) as host:
            key = b'init'
            deadline = time.monotonic() + 0.5
            while host.poll() is None:
                w, h = os.get_terminal_size()
                host.stdin.write(f'{h} {max(0, w-1)} '.encode() + key + b'\n')
                host.stdin.flush()
                wait = deadline - time.monotonic()
                if wait > 0 and select.select([fd], [], [], wait)[0]:
                    key = os.read(fd, 1)
                    if key in (b'', b'q', b'\x04'):
                        break
                    if key not in b'12345jk? \ti':
                        key = b'ignore'
                else:
                    key = b''
                    deadline = time.monotonic() + 0.5
        return host.returncode
    finally:
        termios.tcsetattr(fd, termios.TCSADRAIN, saved)
        print('\033[0m\033[?25h\033[?1049l', end='', flush=True)


if __name__ == '__main__':
    try:
        sys.exit(preview())
    except KeyboardInterrupt:
        sys.exit(130)
