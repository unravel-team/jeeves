# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
"""Write Excalidraw scenes in the house style used for architecture sketches.

The style: no roughness, Excalifont, rounded boxes, one colour per component
(app red, computer orange, engine green, models violet, client data blue,
owned tables teal, factory grape), dashed boundaries, and design-note cards
along the bottom. Scenes are plain JSON, so they open and edit in Excalidraw.

Anchors for arrows are "<id>.<side>" or "<id>.<side>:<fraction>", where side
is t, b, l or r and fraction runs along the edge (0 = top or left).
"""

import hashlib
import json
from pathlib import Path

TEXT = "#1e1e1e"
MUTED = "#495057"
ARROW = "#343a40"

KINDS = {
    "app": ("#e03131", "#fff5f5"),
    "computer": ("#e8590c", "#fff4e6"),
    "engine": ("#2f9e44", "#ebfbee"),
    "model": ("#7048e8", "#f3f0ff"),
    "data": ("#1971c2", "#e7f5ff"),
    "owned": ("#0c8599", "#e3fafc"),
    "factory": ("#9c36b5", "#f8f0fc"),
    "neutral": ("#495057", "#f1f3f5"),
    "file": ("#495057", "#ffffff"),
    "note": ("#ced4da", "#f8f9fa"),
}
BOUNDARY = ("#1971c2", "#f5faff")
GROUP = (MUTED, "transparent")

SANS, MONO = 5, 3
CHAR = {SANS: 0.62, MONO: 0.6}   # generous: sets element widths
WRAP = {SANS: 0.53, MONO: 0.6}   # measured: where lines actually end
LINE = 1.25


def _seed(key):
    return int(hashlib.sha1(key.encode()).hexdigest()[:8], 16) % 2_000_000_000


def text_size(s, size, family=SANS):
    lines = s.split("\n")
    return max(len(l) for l in lines) * size * CHAR[family], len(lines) * size * LINE


def wrap(s, width, size, family=SANS, indent=""):
    """Wrap one paragraph to a pixel width; continuation lines get indent."""
    per = max(8, int(width / (size * WRAP[family])))
    out, line = [], ""
    for word in s.split(" "):
        cand = f"{line} {word}" if line else word
        if len(cand) > per and line:
            out.append(line)
            line = indent + word
        else:
            line = cand
    out.append(line)
    return "\n".join(out)


def bullets(items, width, size=15, family=SANS):
    return "\n".join(wrap(f"• {i}", width, size, family, indent="   ") for i in items)


class Scene:
    def __init__(self):
        self.els = []
        self.ids = {}

    # -- primitives ---------------------------------------------------------

    def _add(self, el):
        if el["id"] in self.ids:
            raise ValueError(f"duplicate id {el['id']}")
        self.els.append(el)
        self.ids[el["id"]] = el
        return el

    def _base(self, id, type, x, y, w, h, stroke, bg, **kw):
        el = {
            "id": id, "type": type, "x": x, "y": y, "width": w, "height": h,
            "angle": 0, "strokeColor": stroke, "backgroundColor": bg,
            "fillStyle": "solid", "strokeWidth": kw.pop("strokeWidth", 1.5),
            "strokeStyle": kw.pop("strokeStyle", "solid"), "roughness": 0,
            "opacity": 100, "groupIds": [], "frameId": None,
            "roundness": kw.pop("roundness", {"type": 3}),
            "seed": _seed(id), "version": 1, "versionNonce": _seed(id + "#"),
            "isDeleted": False, "boundElements": [], "updated": 1,
            "link": None, "locked": False,
        }
        el.update(kw)
        return el

    def text(self, id, x, y, s, size=16, color=TEXT, family=SANS, align="left",
             valign="top", container=None):
        w, h = text_size(s, size, family)
        return self._add(self._base(
            id, "text", x, y, round(w, 2), round(h, 2), color, "transparent",
            strokeWidth=1, roundness=None, text=s, originalText=s,
            fontSize=size, fontFamily=family, textAlign=align,
            verticalAlign=valign, containerId=container, autoResize=True,
            lineHeight=LINE))

    def rect(self, id, x, y, w, h, kind="neutral", dashed=False, colors=None,
             strokeWidth=1.5):
        stroke, bg = colors or KINDS[kind]
        return self._add(self._base(
            id, "rectangle", x, y, w, h, stroke, bg, strokeWidth=strokeWidth,
            strokeStyle="dashed" if dashed else "solid"))

    # -- composites ---------------------------------------------------------

    def box(self, id, x, y, w, h, label, kind="neutral", size=16, family=SANS,
            color=TEXT):
        """A rectangle with centred, bound text."""
        r = self.rect(id, x, y, w, h, kind)
        tw, th = text_size(label, size, family)
        self.text(f"{id}_t", x + (w - tw) / 2, y + (h - th) / 2, label, size,
                  color, family, align="center", valign="middle", container=id)
        r["boundElements"].append({"type": "text", "id": f"{id}_t"})
        return r

    def card(self, id, x, y, w, kind, title, items=None, body=None, h=None,
             title_size=18, size=15, family=SANS, pad=22):
        """A rectangle with a heading and left-aligned body text (bullets or raw)."""
        if body is None:
            body = bullets(items or [], w - 2 * pad, size, family)
        bw, bh = text_size(body, size, family) if body else (0, 0)
        th = title_size * LINE if title else 0
        gap = 14 if title and body else 0
        if h is None:
            h = round(pad + th + gap + bh + pad)
        self.rect(id, x, y, w, h, kind)
        if title:
            self.text(f"{id}_h", x + pad, y + pad, title, title_size, TEXT)
        if body:
            self.text(f"{id}_b", x + pad, y + pad + th + gap, body, size, MUTED, family)
        return self.ids[id]

    def zone(self, id, x, y, w, h, label, boundary=True, label_at="top", size=18,
             label_dx=20):
        """A dashed system boundary or component group."""
        colors = BOUNDARY if boundary else GROUP
        self.rect(id, x, y, w, h, dashed=True, colors=colors)
        color = BOUNDARY[0] if boundary else MUTED
        ly = y + 12 if label_at == "top" else y + h - size * LINE - 10
        self.text(f"{id}_h", x + label_dx, ly, label, size, color)

    def title(self, title, subtitle, x=40, y=30):
        self.text("title", x, y, title, 34, TEXT)
        self.text("subtitle", x, y + 50, subtitle, 18, MUTED)

    def notes(self, x, y, cards, w=560, gap=36, heading="Design notes", h=None):
        self.text("notes_h", x, y, heading, 22, TEXT)
        hs = []
        for i, (t, items) in enumerate(cards):
            body = bullets(items, w - 44, 15)
            hs.append(round(22 + 18 * LINE + 14 + text_size(body, 15)[1] + 26))
        h = h or max(hs)
        for i, (t, items) in enumerate(cards):
            self.card(f"note{i}", x + i * (w + gap), y + 42, w, "note", t, items, h=h)

    # -- arrows -------------------------------------------------------------

    def anchor(self, ref):
        if isinstance(ref, tuple):
            return None, ref, None
        eid, _, side = ref.partition(".")
        side, _, frac = side.partition(":")
        f = float(frac) if frac else 0.5
        e = self.ids[eid]
        x, y, w, h = e["x"], e["y"], e["width"], e["height"]
        pt = {"t": (x + w * f, y), "b": (x + w * f, y + h),
              "l": (x, y + h * f), "r": (x + w, y + h * f)}[side]
        return eid, pt, side

    def arrow(self, id, a, b, via=None, label=None, both=False, dashed=False,
              size=16, head=True):
        """An arrow from anchor a to anchor b, through waypoints if given.

        With no waypoints, a misaligned pair is joined by one or two right
        angles, chosen from the sides the arrow leaves and enters.
        """
        ea, pa, sa = self.anchor(a)
        eb, pb, sb = self.anchor(b)
        pts = [pa]
        if via:
            pts += list(via)
        elif pa[0] != pb[0] and pa[1] != pb[1]:
            horiz = lambda s: s in ("l", "r")
            if horiz(sa) and horiz(sb):
                mx = (pa[0] + pb[0]) / 2
                pts += [(mx, pa[1]), (mx, pb[1])]
            elif not horiz(sa) and not horiz(sb or "t"):
                my = (pa[1] + pb[1]) / 2
                pts += [(pa[0], my), (pb[0], my)]
            elif horiz(sa):
                pts.append((pb[0], pa[1]))
            else:
                pts.append((pa[0], pb[1]))
        pts.append(pb)
        x0, y0 = pts[0]
        rel = [[round(px - x0, 2), round(py - y0, 2)] for px, py in pts]
        xs, ys = [p[0] for p in rel], [p[1] for p in rel]
        el = self._add(self._base(
            id, "arrow", x0, y0, max(xs) - min(xs), max(ys) - min(ys), ARROW,
            "transparent", strokeWidth=2, roundness=None,
            strokeStyle="dashed" if dashed else "solid", points=rel,
            lastCommittedPoint=None,
            startArrowhead="arrow" if both else None,
            endArrowhead="arrow" if head else None, elbowed=False,
            startBinding={"elementId": ea, "focus": 0, "gap": 4} if ea else None,
            endBinding={"elementId": eb, "focus": 0, "gap": 4} if eb else None))
        for eid in (ea, eb):
            if eid:
                self.ids[eid]["boundElements"].append({"type": "arrow", "id": id})
        if label:
            n = len(pts)
            if n % 2:
                cx, cy = pts[n // 2]
            else:
                (x1, y1), (x2, y2) = pts[n // 2 - 1], pts[n // 2]
                cx, cy = (x1 + x2) / 2, (y1 + y2) / 2
            tw, th = text_size(label, size)
            self.text(f"{id}_t", cx - tw / 2, cy - th / 2, label, size, TEXT,
                      align="center", valign="middle", container=id)
            el["boundElements"].append({"type": "text", "id": f"{id}_t"})
        return el

    # -- output -------------------------------------------------------------

    def scene(self):
        return {"type": "excalidraw", "version": 2,
                "source": "https://excalidraw.com", "elements": self.els,
                "appState": {"viewBackgroundColor": "#ffffff", "gridSize": None},
                "files": {}}

    def save(self, path, force=False):
        """Write the scene unless a file is already there (it may hold hand edits)."""
        path = Path(path)
        if path.exists() and not force:
            return False
        path.write_text(json.dumps(self.scene(), indent=1, ensure_ascii=False) + "\n")
        return True
