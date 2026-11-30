#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
"""Build both offline HTML pages.

Only PNG inlining is retained. No client canvas links, review toolbar, remote
scripts or publication helpers belong in the shareable harness documentation.
"""
import base64
from html.parser import HTMLParser
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[3]
DOCS = Path(__file__).resolve().parent.parent


class Page(HTMLParser):
    def __init__(self):
        super().__init__()
        self.images = 0
        self.ids = set()
        self.fragments = []

    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        if "id" in a:
            if a["id"] in self.ids:
                raise ValueError(f"duplicate HTML id: {a['id']}")
            self.ids.add(a["id"])
        if tag in ("link", "iframe", "object", "embed", "video", "audio", "source"):
            raise ValueError(f"page must not depend on <{tag}>")
        if tag == "script" and "src" in a:
            raise ValueError("page must not depend on external scripts")
        if tag == "img":
            if a.get("id") == "zoom-image" and "src" not in a and a.get("alt"):
                return  # Filled from an already-inlined figure on user interaction.
            if not a.get("src", "").startswith("data:image/png;base64,") or not a.get("alt"):
                raise ValueError("every figure image must be inlined and have alternate text")
            self.images += 1
        if tag == "a" and a.get("href", "").startswith("#"):
            self.fragments.append(a["href"][1:])


def build(name):
    source = DOCS / f"{name}.src.html"
    html = source.read_text()
    for path in re.findall(r'<code class="source">([^<]+)</code>', html):
        if not (ROOT / path).is_file():
            raise ValueError(f"missing code reference: {path}")

    def inline(match):
        path = (DOCS / match.group(1)).resolve()
        if path.parent != DOCS / "diagrams":
            raise ValueError("images must come from diagrams/")
        data = path.read_bytes()
        if not data.startswith(b'\x89PNG\r\n\x1a\n'):
            raise ValueError(f"not a PNG: {path.name}")
        return 'src="data:image/png;base64,' + base64.b64encode(data).decode("ascii") + '"'

    html, count = re.subn(r'src="([^"]+\.png)"', inline, html)
    if not count or re.search(r'@import|url\s*\(', html, re.I):
        raise ValueError("page needs diagrams and must not load CSS resources")
    page = Page()
    page.feed(html)
    if set(page.fragments) - page.ids:
        raise ValueError("broken table-of-contents fragment")
    if page.images != count:
        raise ValueError("not all images were inlined")
    if html.count("</body>") != 1:
        raise ValueError("expected one document body")
    out = DOCS / f"{name}.html"
    out.write_text(html)
    print(f"wrote docs/architecture/{out.name}: {count} inlined PNGs, {out.stat().st_size:,} bytes; offline resources checked")


if __name__ == "__main__":
    for name in ("architecture", "design"):
        build(name)
