#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
# EXAMPLE ONLY. Review docs/permissions.md before adapting and installing into
# <jeeves-home>/.agents/hooks.json or ~/.gemini/config/hooks.json.
# Jeeves never installs operator permission policy automatically.
set -eu

exec python3 -c '
import json, re, sys

payload = json.load(sys.stdin)
tool = payload.get("toolCall") or {}
name = tool.get("name") or ""
args = tool.get("args") or {}

def deny(reason):
    print(json.dumps({"decision": "deny", "reason": reason}))
    raise SystemExit(0)

def allow():
    print(json.dumps({"decision": "allow"}))
    raise SystemExit(0)

if name in ("read_file", "write_file", "edit_file"):
    path = str(args.get("Path") or "")
    secret_patterns = (
        r"(^|/)\.env($|\.)",
        r"\.pem$",
        r"(^|/)\.ssh(/|$)",
        r"(^|/)\.aws(/|$)",
        r"(^|/)\.config/gcloud(/|$)",
        r"(^|/)\.pi/agent/auth\.json$",
        r"(^|/)\.claude\.json$",
        r"(^|/)\.pgpass$",
        r"(^|/)credentials\.json$",
    )
    for pat in secret_patterns:
        if re.search(pat, path):
            deny(f"credential path blocked by operator policy: {path}")
    print(json.dumps({}))
    raise SystemExit(0)

if name == "run_command":
    cmd = str(args.get("CommandLine") or "").strip()
    deny_patterns = (
        (r"\bgit\b.*\bpush\b", "remote writes need separate operator approval"),
        (r"\bjj\b.*\bgit\b.*\bpush\b", "remote writes need separate operator approval"),
        (r"\b(npm|pnpm|bun|cargo)\b.*\bpublish\b", "publishing needs separate operator approval"),
        (r"\bgh\b.*\brelease\b.*\b(create|upload)\b", "releases need separate operator approval"),
        (r"\b(rm|rmdir|shred|unlink)\b", "destructive deletion needs separate operator approval"),
        (r"\bsudo\b", "privilege escalation is blocked by operator policy"),
        (r"\bgit\b.*\b(reset|clean)\b", "preserve local work"),
        (r"\bjj\b.*\b(abandon|restore)\b", "preserve local work"),
    )
    for pat, reason in deny_patterns:
        if re.search(pat, cmd):
            deny(reason)
    allow_prefixes = (
        "jeeves status",
        "jeeves tasks",
        "jeeves doctor",
        "jeeves worker list",
        "jeeves intercom list",
        "br ready",
        "br show ",
        "jj status",
        "jj diff",
        "jj log",
        "git status",
        "git diff",
        "git log",
        "rex version",
    )
    for prefix in allow_prefixes:
        if cmd == prefix.strip() or cmd.startswith(prefix):
            allow()

print(json.dumps({}))
'
