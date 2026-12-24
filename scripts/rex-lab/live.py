#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
"""Run the real cockpit block of this checkout on a private Rex server.

preview.py replays a simulated block without Rex. This script starts a Rex
server of its own on a socket in a temporary directory, loads the cockpit
Lua files of this checkout into it, and answers every Jeeves command with
synthetic data from fake_jeeves.py. It never reads the Rex configuration of
the operator, the running Rex server, or a Jeeves home.

  live.py                     mirror the board in this terminal (Ctrl+C ends)
  live.py shot --view work    print one frame and exit
  live.py shot --theme light --format html > /tmp/light.html
                              one frame as a page, in the light colors
  live.py check               run rex config check on the lab configuration, then
                              load the cockpit plugin on the private server
  live.py shot --view local-changes --jeeves zig-out/bin/jeeves --home /tmp/lab/home --keys "P y <wait:5>"
                              push from a real Jeeves home. Use a home whose repositories are
                              test fixtures with local remotes: y runs a real push
  live.py shot --launch '{"command":"tasks","task":"lab-101","target":"Jeeves: Tasks · lab-101"}'
                              open a decision board, as jeeves tasks --task lab-101 does
  live.py shot --view local-changes --keys "C 1" --clipboard
                              copy the first choice of the Copy sheet, then print what the server holds
"""
import argparse
import json
import os
import select
import shutil
import subprocess
import sys
import tempfile
import termios
import time
import tty

HERE = os.path.dirname(os.path.abspath(__file__))
ASSETS = os.path.join(os.path.dirname(os.path.dirname(HERE)), "src", "assets", "rex")
FLAVOR = "org.jeeves.cockpit.board"
KEYS = {"\r": "enter", "\n": "enter", "\t": "tab", "\x7f": "backspace", "\x1b": "esc", " ": "space",
        "\x1b[A": "up", "\x1b[B": "down", "\x1b[C": "right", "\x1b[D": "left", "\x1b[5~": "pageup",
        "\x1b[6~": "pagedown", "\x1b[Z": "shift+tab", "\x0b": "ctrl+k", "\x10": "ctrl+p"}
SHIFTED = {"?": "shift+/", "*": "shift+8", "!": "shift+1", "<": "shift+,", ">": "shift+."}
# Page colors for an HTML frame: background, text, and the 16 terminal colors.
PAPER = {"dark": ("#0a0f1b", "#d6deeb"), "light": ("#ffffff", "#1f2328")}
ANSI = ["#3b4252", "#c62828", "#1a7f37", "#a05a00", "#0969da", "#6f42c1", "#0b7285", "#8c959f",
        "#6e7781", "#fa8888", "#7fd88f", "#eac46d", "#88bbff", "#c5a8ff", "#82e2ed", "#f6f8fa"]


def lua(text):
    return '"' + "".join(c if c.isalnum() or c in "/._- " else "\\%03d" % ord(c) for c in text) + '"'


class Lab:
    def __init__(self, jeeves=None, home=None):
        # The fake answers by default. A real binary needs a home, and the reverse.
        self.jeeves = os.path.abspath(jeeves) if jeeves else os.path.join(HERE, "fake_jeeves.py")
        self.home = os.path.abspath(home) if home else None
        self.rex = shutil.which("rex")
        if not self.rex:
            sys.exit("rex is not on PATH. The lab needs the Rex command-line tool.")
        self.root = tempfile.mkdtemp(prefix="jeeves-ux-lab-")
        self.socket = "unix://" + os.path.join(self.root, "sock")
        self.server = None

    def call(self, *args, check=True):
        done = subprocess.run([self.rex, "-S", self.socket, "--autostart=false", *args],
                              capture_output=True, text=True, timeout=20)
        if check and done.returncode != 0:
            raise RuntimeError("rex %s failed: %s" % (" ".join(args[:3]), done.stderr.strip()))
        return done.stdout

    def api(self, method, payload):
        return json.loads(self.call("api", "call", method, json.dumps(payload)) or "{}")

    def write_config(self, theme="auto"):
        config = os.path.join(self.root, "config")
        os.makedirs(config)
        with open(os.path.join(ASSETS, "cockpit_ux.lua"), encoding="utf-8") as handle:
            ux = handle.read()
        with open(os.path.join(ASSETS, "cockpit_plugin.lua"), encoding="utf-8") as handle:
            plugin = handle.read()
        if theme != "auto":
            # A server without an app draws the dark color of each pair.
            # A fixed set shows the other one.
            fixed = plugin.replace("ux.styles()", "ux.styles(%s)" % lua(theme))
            if fixed == plugin:
                sys.exit("cockpit_plugin.lua no longer calls ux.styles(). Update live.py.")
            plugin = fixed
        # The same file that jeeves init assembles, with lab paths in the header.
        header = "local dir,home,exe,tool_dirs = %s,%s,%s,%s\n" % (
            lua(ASSETS), lua(self.home or self.root), lua(self.jeeves), lua(""))
        with open(os.path.join(config, "jeeves_cockpit.lua"), "w", encoding="utf-8") as handle:
            handle.write(header + "local load_ux = function()\n" + ux + "end\n" + plugin)
        with open(os.path.join(config, "init.lua"), "w", encoding="utf-8") as handle:
            handle.write("rex.plugin{name='org.jeeves.cockpit', module='jeeves_cockpit'}\n")
        return config

    def start(self, view, columns, rows, launch=None, theme="auto"):
        config = self.write_config(theme)
        # The plugin refuses an inherited worker identity. REX_SERVER keeps any
        # rex command that the plugin starts on the private server.
        env = {k: v for k, v in os.environ.items() if not k.startswith(("JEEVES_", "REX_"))}
        env["REX_SERVER"] = self.socket
        with open(os.path.join(self.root, "server.log"), "w", encoding="utf-8") as log:
            self.server = subprocess.Popen(
                [self.rex, "server", "run", "--listen", self.socket, "--state-dir", os.path.join(self.root, "state"),
                 "--config", os.path.join(config, "init.lua"), "--restore=false"],
                stdout=log, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, env=env)
        deadline = time.time() + 15
        while FLAVOR not in self.call("block", "types", check=False):
            if time.time() > deadline or self.server.poll() is not None:
                raise RuntimeError("The private Rex server did not offer the cockpit. See %s/server.log" % self.root)
            time.sleep(0.2)
        self.session = json.loads(self.call("new", "lab", "--json"))["session_id"]
        host = json.loads(self.call("api", "call", "server.status"))["host_id"]
        options = dict({"session_id": self.session, "host_id": host, "view": view}, **(launch or {}))
        created = json.loads(self.call("block", "new", "-s", self.session, FLAVOR, json.dumps(options), "--json"))
        self.block = created["block_ids"][0]
        self.resize(columns, rows)

    def target(self):
        return {"session_id": self.session, "block_id": self.block}

    def resize(self, columns, rows):
        self.api("block.method", dict(self.target(), method="resize", args={"columns": columns, "rows": rows}))

    def key(self, name, text=None):
        payload = {"key": name}
        if text:
            payload["text"] = text
        self.api("block.event", dict(self.target(), event={"type": "key", "payload": payload}))

    def press(self, char):
        """Send one terminal input sequence as the key event a Rex app sends."""
        if char in KEYS:
            # A server with no app drops an arrow, page or Esc key that has no
            # text. The terminal sequence of the key is that text.
            self.key(KEYS[char], char if char.startswith("\x1b") else None)
        elif char in SHIFTED:
            self.key(SHIFTED[char], char)
        elif len(char) == 1 and char.isalpha() and char.isupper():
            self.key("shift+" + char.lower(), char)
        elif len(char) == 1 and char.isprintable():
            self.key(char, char)

    def click(self, column, row):
        """Press the left button on a cell. The wire counts cells from zero."""
        payload = {"x": column - 1, "y": row - 1, "button": "left", "action": "press"}
        self.api("block.event", dict(self.target(), event={"type": "mouse", "payload": payload}))

    def frame(self, fmt="vt"):
        return self.call("capture", "-s", self.session, "-b", self.block, "--format=" + fmt, check=False)

    def stop(self):
        if self.server and self.server.poll() is None:
            self.server.terminate()
            try:
                self.server.wait(timeout=10)
            except subprocess.TimeoutExpired:
                self.server.kill()
        shutil.rmtree(self.root, ignore_errors=True)


def tokens(text):
    """Split 'j j : w o r k <enter> <click:40,1> <wait:2>' into steps."""
    names = {"<enter>": "\r", "<esc>": "\x1b", "<tab>": "\t", "<up>": "\x1b[A", "<down>": "\x1b[B",
             "<right>": "\x1b[C", "<left>": "\x1b[D", "<shift+tab>": "\x1b[Z",
             "<space>": " ", "<backspace>": "\x7f", "<ctrl+k>": "\x0b"}
    return [names.get(part, part) for part in text.split()]


def shot(lab, args):
    for token in tokens(args.keys):
        if token.startswith("<wait:"):
            time.sleep(float(token[6:-1]))
        elif token.startswith("<click:"):
            column, row = token[7:-1].split(",")
            lab.click(int(column), int(row))
        else:
            lab.press(token)
            time.sleep(0.15)
    time.sleep(args.settle)
    frame = lab.frame(args.format)
    if args.format == "html":
        back, text = PAPER["light" if args.theme == "light" else "dark"]
        colors = "".join("--vt-palette-%d:%s;" % pair for pair in enumerate(ANSI))
        frame = ("<!doctype html><meta charset='utf-8'><title>Jeeves cockpit, %s</title>"
                 "<body style='margin:16px;background:%s;color:%s;font:14px/1.25 Menlo,monospace;%s'>%s"
                 % (args.theme, back, text, colors, frame))
    sys.stdout.write(frame)
    if args.clipboard:
        # The text that the board last copied, as the server holds it for a client,
        # and whether the block asks the app for mouse events in place of a text selection.
        # The read fails when the board copied nothing.
        held = json.loads(lab.call("api", "call", "block.method", json.dumps(
            dict(lab.target(), method="clipboard_read", args={})), check=False) or "{}")
        modes = lab.api("block.method", dict(lab.target(), method="modes", args={}))["modes"]
        tracking = any(mode["set"] for mode in modes if mode["name"].startswith("mouse_event_"))
        print(json.dumps({"clipboard": held.get("data"), "mouse_tracking": tracking}, sort_keys=True))
    if args.summary:
        print(json.dumps(lab.api("block.method", dict(lab.target(), method="summary", args={})), sort_keys=True))


def read_key(fd):
    data = os.read(fd, 1).decode("utf-8", "replace")
    if data == "\x1b":
        while select.select([fd], [], [], 0.02)[0]:
            data += os.read(fd, 1).decode("utf-8", "replace")
    elif data and ord(data) >= 0xC0:
        while select.select([fd], [], [], 0.02)[0] and len(data.encode()) < 4:
            data = (data.encode("utf-8", "surrogateescape") + os.read(fd, 1)).decode("utf-8", "replace")
    return data


def mirror(lab):
    fd = sys.stdin.fileno()
    saved = termios.tcgetattr(fd)
    size = None
    last = None
    try:
        tty.setraw(fd)
        sys.stdout.write("\x1b[?1049h\x1b[?25l")
        while True:
            now = shutil.get_terminal_size()
            if now != size:
                size = now
                lab.resize(now.columns, now.lines)
                last = None
            if select.select([fd], [], [], 0.1)[0]:
                key = read_key(fd)
                if key == "\x03":
                    return
                lab.press(key)
            frame = lab.frame()
            if not frame.strip():
                return  # q at the root closed the board.
            if frame != last:
                last = frame
                body = frame.rstrip("\r\n").replace("\r\n", "\n").replace("\n", "\r\n")
                sys.stdout.write("\x1b[H\x1b[2J" + body)
                sys.stdout.flush()
    finally:
        sys.stdout.write("\x1b[?25h\x1b[?1049l")
        sys.stdout.flush()
        termios.tcsetattr(fd, termios.TCSADRAIN, saved)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("mode", nargs="?", default="mirror", choices=["mirror", "shot", "check"])
    parser.add_argument("--view", default="work", choices=["reports", "work", "local-changes", "housekeeping"])
    parser.add_argument("--size", default="140x40", help="columns x rows for shot (default 140x40)")
    parser.add_argument("--keys", default="", help="steps for shot: keys, <enter>, <esc>, <click:COLUMN,ROW>, <wait:SECONDS>")
    parser.add_argument("--format", default="text", choices=["text", "vt", "html"])
    parser.add_argument("--theme", default="auto", choices=["auto", "light", "dark"],
                        help="auto keeps the light and dark pairs. light or dark fixes one set for a capture")
    parser.add_argument("--settle", type=float, default=1.0, help="seconds to wait before the capture")
    parser.add_argument("--launch", default="{}", help="JSON with more block options: command, project, task, entry, target, needs_you")
    parser.add_argument("--jeeves", help="a real jeeves binary in place of fake_jeeves.py. Needs --home")
    parser.add_argument("--home", help="the Jeeves home that the real binary reads")
    parser.add_argument("--clipboard", action="store_true",
                        help="for shot: print the text that the board copied last, and whether the block tracks the mouse")
    parser.add_argument("--summary", action="store_true", help="for shot: print the summary of the board after the frame")
    args = parser.parse_args()
    columns, rows = (int(n) for n in args.size.split("x"))
    if bool(args.jeeves) != bool(args.home):
        sys.exit("Give --jeeves and --home together.")
    lab = Lab(args.jeeves, args.home)
    try:
        if args.mode == "check":
            # The file check needs no server. The server then loads the plugin.
            done = subprocess.run([lab.rex, "config", "check", os.path.join(lab.write_config(), "init.lua")],
                                  capture_output=True, text=True, timeout=20)
            sys.stdout.write(done.stdout + done.stderr)
            if done.returncode != 0:
                sys.exit(done.returncode)
            shutil.rmtree(os.path.join(lab.root, "config"))
            lab.start(args.view, columns, rows)
            print("The private Rex server loaded the cockpit plugin and created a board.")
            return
        if args.mode == "mirror":
            if not sys.stdin.isatty():
                sys.exit("The mirror needs a terminal. Use: live.py shot")
            size = shutil.get_terminal_size()
            columns, rows = size.columns, size.lines
        lab.start(args.view, columns, rows, json.loads(args.launch), args.theme)
        time.sleep(1.0)
        if args.mode == "shot":
            shot(lab, args)
        else:
            mirror(lab)
    finally:
        lab.stop()


main()
