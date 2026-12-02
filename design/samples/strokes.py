"""Brush strokes for the sample works: glyph data, stroke dynamics and the sheet they go on.

Everything here works in centimetres on the sheet, y pointing down. A `Sheet` collects the
ops the baker in the app plays (`Hanmo/Samples/SampleBaker.swift`).
"""

import json
import math
import random
import re
import uuid
from pathlib import Path

# Desk brushes, as in Models.swift: id -> (max width cm, softness)
BRUSHES = {
    "xiaokai": (0.5, 0.2),
    "zhongkai": (1.2, 0.5),
    "dakai": (2.3, 0.8),
    "dou": (4.5, 0.9),
}

INK = {
    "black": (0.07, 0.065, 0.06),
    "songyan": (0.07, 0.085, 0.11),
    "zhusha": (0.80, 0.17, 0.10),
    "huaqing": (0.13, 0.25, 0.42),
    "zheshi": (0.52, 0.27, 0.14),
    "shilv": (0.16, 0.45, 0.36),
    "tenghuang": (0.90, 0.68, 0.12),
}


def force_for(press, brush):
    """Pencil force that makes the engine press the brush down by `press` (0…1), at a
    sensitivity of 1 (see StrokeEngine.targetPress)."""
    soft = BRUSHES[brush][1]
    gain = 1.9 + 0.25 * soft
    return max(0.0, min(1.0, press)) ** (1 / 1.2) / gain


def width_at(press, brush, scale):
    return BRUSHES[brush][0] * scale * (0.045 + 0.955 * press)


def pick_brush(max_width):
    """The smallest desk brush that reaches `max_width` cm without being scaled up much."""
    for b in ("xiaokai", "zhongkai", "dakai", "dou"):
        if BRUSHES[b][0] * 1.5 >= max_width:
            return b, max_width / BRUSHES[b][0]
    return "dou", max_width / BRUSHES["dou"][0]


# MARK: - Geometry

def dist(a, b):
    return math.hypot(b[0] - a[0], b[1] - a[1])


def length(pts):
    return sum(dist(pts[i], pts[i + 1]) for i in range(len(pts) - 1))


def resample(pts, step):
    """Evenly spaced points along a polyline, with the arc length at each."""
    out = [(pts[0][0], pts[0][1], 0.0)]
    acc = 0.0
    carry = 0.0
    for i in range(len(pts) - 1):
        a, b = pts[i], pts[i + 1]
        seg = dist(a, b)
        if seg < 1e-9:
            continue
        d = step - carry
        while d <= seg:
            t = d / seg
            out.append((a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, acc + d))
            d += step
        carry = seg - (d - step)
        acc += seg
    if dist(out[-1], pts[-1]) > step * 0.2:
        out.append((pts[-1][0], pts[-1][1], acc))
    return out


def smooth(pts, passes=2):
    """Chaikin corner cutting, keeping both ends."""
    for _ in range(passes):
        if len(pts) < 3:
            return pts
        new = [pts[0]]
        for i in range(len(pts) - 1):
            a, b = pts[i], pts[i + 1]
            new.append((0.75 * a[0] + 0.25 * b[0], 0.75 * a[1] + 0.25 * b[1]))
            new.append((0.25 * a[0] + 0.75 * b[0], 0.25 * a[1] + 0.75 * b[1]))
        new.append(pts[-1])
        pts = new
    return pts


def turn(a, b, c):
    """Angle in degrees between a→b and b→c."""
    v1 = (b[0] - a[0], b[1] - a[1])
    v2 = (c[0] - b[0], c[1] - b[1])
    n1, n2 = math.hypot(*v1), math.hypot(*v2)
    if n1 < 1e-9 or n2 < 1e-9:
        return 0.0
    cos = (v1[0] * v2[0] + v1[1] * v2[1]) / (n1 * n2)
    return math.degrees(math.acos(max(-1.0, min(1.0, cos))))


def arc(cx, cy, rx, ry, a0, a1, n=24):
    """Points on an ellipse from angle a0 to a1 (degrees, 0 = right, 90 = down)."""
    return [(cx + rx * math.cos(math.radians(a0 + (a1 - a0) * i / n)),
             cy + ry * math.sin(math.radians(a0 + (a1 - a0) * i / n))) for i in range(n + 1)]


def bezier(p0, p1, p2, p3, n=16):
    out = []
    for i in range(n + 1):
        t = i / n
        u = 1 - t
        out.append((u ** 3 * p0[0] + 3 * u * u * t * p1[0] + 3 * u * t * t * p2[0] + t ** 3 * p3[0],
                    u ** 3 * p0[1] + 3 * u * u * t * p1[1] + 3 * u * t * t * p2[1] + t ** 3 * p3[1]))
    return out


# MARK: - Glyph data

class Glyphs:
    """Stroke centre lines in a unit box (y down), from Make Me a Hanzi and KanjiVG."""

    def __init__(self, hanzi_path, kanjivg_dir):
        self.hanzi_path = Path(hanzi_path)
        self.kanjivg_dir = Path(kanjivg_dir)
        self._hanzi = None

    def _load_hanzi(self):
        if self._hanzi is None:
            self._hanzi = {}
            with open(self.hanzi_path, encoding="utf-8") as f:
                for line in f:
                    entry = json.loads(line)
                    self._hanzi[entry["character"]] = entry["medians"]
        return self._hanzi

    def hanzi(self, ch):
        medians = self._load_hanzi().get(ch)
        if medians is None:
            raise KeyError(f"no stroke data for {ch!r}")
        # Make Me a Hanzi draws in a 1024 box with y up and the baseline at -124.
        return [[(x / 1024, (900 - y) / 1024) for x, y in m] for m in medians]

    def kanjivg(self, ch):
        path = self.kanjivg_dir / f"{ord(ch):05x}.svg"
        text = path.read_text(encoding="utf-8")
        strokes = []
        for d in re.findall(r'<path[^>]*\sd="([^"]+)"', text):
            pts = svg_path(d)
            if len(pts) >= 2:
                strokes.append([(x / 109, y / 109) for x, y in pts])
        return strokes


def svg_path(d):
    """Flattens an SVG path's M, C, S, L, H, V commands (absolute or relative)."""
    tokens = re.findall(r"[MmCcSsLlHhVvZz]|-?\d*\.?\d+(?:e-?\d+)?", d)
    pts = []
    i = 0
    cmd = None
    cur = (0.0, 0.0)
    last_ctrl = None

    def num():
        nonlocal i
        v = float(tokens[i])
        i += 1
        return v

    while i < len(tokens):
        if re.match(r"[A-Za-z]", tokens[i]):
            cmd = tokens[i]
            i += 1
            if cmd in "Zz":
                continue
        rel = cmd.islower()
        c = cmd.upper()
        ox, oy = (cur if rel else (0.0, 0.0))
        if c == "M":
            cur = (ox + num(), oy + num())
            pts.append(cur)
            cmd = "l" if rel else "L"
            last_ctrl = None
        elif c == "L":
            cur = (ox + num(), oy + num())
            pts.append(cur)
            last_ctrl = None
        elif c == "H":
            cur = ((ox if rel else 0) + num(), cur[1])
            pts.append(cur)
        elif c == "V":
            cur = (cur[0], (oy if rel else 0) + num())
            pts.append(cur)
        elif c == "C":
            p1 = (ox + num(), oy + num())
            p2 = (ox + num(), oy + num())
            p3 = (ox + num(), oy + num())
            pts += bezier(cur, p1, p2, p3, 10)[1:]
            last_ctrl = p2
            cur = p3
        elif c == "S":
            p1 = (2 * cur[0] - last_ctrl[0], 2 * cur[1] - last_ctrl[1]) if last_ctrl else cur
            p2 = (ox + num(), oy + num())
            p3 = (ox + num(), oy + num())
            pts += bezier(cur, p1, p2, p3, 10)[1:]
            last_ctrl = p2
            cur = p3
        else:
            raise ValueError(f"unsupported path command {cmd}")
    return pts


# MARK: - The sheet

class Sheet:
    def __init__(self, slug, title, paper, width, height, guide=None, drying=0.45, age=0, seed=1):
        self.slug = slug
        self.title = title
        self.paper = paper
        self.w = width
        self.h = height
        self.guide = guide
        self.drying = drying
        self.age = age
        self.ops = []
        self.rng = random.Random(seed)

    def add(self, pts, press, times, brush, scale, *, ink="black", strength=0.85, load=None,
            altitude=1.1, azimuth=(0.6, 0.8), hold=0.0, after=0.2):
        """One touch of the brush along `pts` (cm), with the press (0…1) and the time (s) at each."""
        p = []
        for (x, y), pr, t in zip(pts, press, times):
            p += [round(x / self.w, 5), round(y / self.h, 5), round(t, 4), round(force_for(pr, brush), 4)]
        op = {"kind": "stroke", "brush": brush, "scale": round(scale, 4), "rgb": list(INK[ink]) if isinstance(ink, str) else list(ink),
              "strength": strength, "altitude": altitude, "azimuth": list(azimuth), "hold": hold, "after": after, "p": p}
        if load is not None:
            op["load"] = load
        self.ops.append(op)

    def erase(self, pts, radius, after=0.0):
        p = []
        for x, y in pts:
            p += [round(x / self.w, 5), round(y / self.h, 5), 0, 0]
        self.ops.append({"kind": "erase", "radiusCM": radius, "after": after, "p": p})

    def rest(self, seconds):
        if self.ops:
            self.ops[-1]["after"] = self.ops[-1].get("after", 0) + seconds

    def save(self, folder):
        script = {
            "slug": self.slug,
            "id": str(uuid.uuid5(uuid.NAMESPACE_URL, "https://hanmo.app/samples/" + self.slug)).upper(),
            "title": self.title,
            "paper": self.paper,
            "widthCM": self.w,
            "heightCM": self.h,
            "drying": self.drying,
            "age": self.age,
            "ops": self.ops,
        }
        if self.guide:
            script["guide"] = self.guide
        Path(folder).mkdir(parents=True, exist_ok=True)
        (Path(folder) / f"{self.slug}.json").write_text(json.dumps(script, ensure_ascii=False, separators=(",", ":")))


# MARK: - Writing

class Hand:
    """How one writer moves the brush: stroke weight, pace, and when to dip."""

    def __init__(self, sheet, size, weight=0.08, ink="black", strength=0.85, load=0.8, dip_every=1,
                 pace=1.0, brush=None, wobble=0.012):
        self.sheet = sheet
        self.size = size
        self.body_width = size * weight
        max_width = self.body_width / 0.57
        if brush:
            self.brush, self.scale = brush, max_width / BRUSHES[brush][0]
        else:
            self.brush, self.scale = pick_brush(max_width)
        self.ink = ink
        self.strength = strength
        self.load = load
        # A small brush holds little: it has to go back to the inkstone for every character.
        self.dip_every = 1 if size < 4.5 else min(dip_every, 2)
        self.pace = pace
        self.wobble = wobble
        self.count = 0

    @property
    def rng(self):
        return self.sheet.rng

    def char(self, strokes, x, y, w=None, h=None, kana=False):
        """Writes a glyph (unit box strokes) with its box's top-left at (x, y) cm."""
        w = w or self.size
        h = h or self.size
        rng = self.rng
        # A hand is never quite square to the grid.
        rot = math.radians(rng.uniform(-1.6, 1.6))
        sx = w * rng.uniform(0.97, 1.03)
        sy = h * rng.uniform(0.97, 1.03)
        dip = self.count % self.dip_every == 0
        self.count += 1
        n = len(strokes)
        for i, s in enumerate(strokes):
            kind = None
            if isinstance(s, dict):
                kind = s.get("kind")
                s = s["pts"]
            pts = []
            for u, v in s:
                du, dv = u - 0.5, v - 0.5
                ru = du * math.cos(rot) - dv * math.sin(rot)
                rv = du * math.sin(rot) + dv * math.cos(rot)
                pts.append((x + (0.5 + ru) * sx, y + (0.5 + rv) * sy))
            self.stroke(pts, load=self.load * rng.uniform(0.94, 1.0) if (dip and i == 0) else None,
                        last=(i == n - 1), kana=kana or kind == "soft", kind=kind)

    def stroke(self, pts, load=None, last=False, kana=False, kind=None):
        """One calligraphic stroke along a centre line (cm): 顿 at the start, and an ending
        chosen from where the line is heading (顿, 出锋, 捺, 点)."""
        size = self.size
        if kana:
            pts = smooth(pts, 1)
        total = length(pts)
        if total < 1e-6:
            pts = [pts[0], (pts[0][0] + 0.01, pts[0][1] + 0.01)]
            total = length(pts)
        rng = self.rng

        # Corners (折) and a final hook (钩).
        corners = []
        acc = 0.0
        for i in range(1, len(pts) - 1):
            acc += dist(pts[i - 1], pts[i])
            ang = turn(pts[i - 1], pts[i], pts[i + 1])
            if ang > 55 and not kana:
                corners.append((acc, ang))
        hook_at = None
        if corners and corners[-1][1] > 85 and total - corners[-1][0] < 0.32 * total:
            hook_at = corners[-1][0]

        # Where the line is heading at the end.
        tail = resample(pts, max(total / 40, 0.02))
        k = max(1, len(tail) // 4)
        ex, ey = tail[-1][0] - tail[-1 - k][0], tail[-1][1] - tail[-1 - k][1]
        hx, hy = pts[-1][0] - pts[0][0], pts[-1][1] - pts[0][1]
        if kind is None:
            if total < 0.2 * size:
                kind = "dot"
            elif hook_at is not None:
                kind = "flick"
            elif ey < -0.25 * abs(ex):
                kind = "flick"           # 提, 挑
            elif ex < -0.3 * abs(ey) or (ex < 0 and ey > 0 and abs(ex) > 0.25 * ey and total > 0.3 * size):
                kind = "sweep"           # 撇
            elif ex > 0 and ey > -0.15 * ex and hx > 0 and hy > 0.35 * hx and total > 0.4 * size and not kana:
                kind = "na"              # 捺
            elif last and abs(ex) < 0.2 * ey and total > 0.55 * size and not kana:
                kind = "needle"          # 悬针
            else:
                kind = "press"           # 顿笔收
        if kana and kind == "press":
            kind = "soft"

        body = 0.55 * rng.uniform(0.92, 1.06)
        zone = self.body_width * 1.1
        step = max(0.04, min(0.15, size / 120))
        line = resample(pts, step)
        # A slight tremor across the line, slow along it.
        phase = rng.uniform(0, 6.28)
        speed = (3.0 + 0.45 * size) * self.pace * rng.uniform(0.9, 1.1)

        press, times = [], []
        t = 0.0
        prev = None
        out = []
        for j, (x, y, s) in enumerate(line):
            s = min(s, total)
            u = s / total
            e = total - s
            p = body
            f = 1.0
            # 起笔: the brush goes down heavily and then lifts to the body of the line.
            if kind not in ("dot", "sweep_light"):
                p += (0.72 - body) * math.exp(-s / (zone * 0.7))
                f *= 0.45 + 0.55 * (1 - math.exp(-s / zone))
            for (cs, ang) in corners:
                if hook_at is not None and cs == hook_at:
                    continue
                g = math.exp(-((s - cs) / zone) ** 2)
                p += 0.2 * g
                f *= 1 - 0.55 * g
            if kind == "press":
                p += (0.7 - body) * math.exp(-e / (zone * 0.7))
                f *= 1 - 0.5 * math.exp(-e / zone)
            elif kind == "soft":
                p *= 0.75 + 0.25 * min(1, e / zone)
            elif kind == "sweep":
                span = max(0.45 * total, 2 * zone)
                if e < span:
                    p *= max(0.03, (e / span) ** 0.9)
                    f *= 1.6
            elif kind == "needle":
                span = max(0.35 * total, 2 * zone)
                if e < span:
                    p *= max(0.04, (e / span) ** 0.8)
                    f *= 1.2
            elif kind == "flick":
                start = hook_at if hook_at is not None else max(0, total - max(0.5 * total, 2 * zone))
                if hook_at is not None:
                    g = math.exp(-((s - hook_at) / zone) ** 2)
                    p += 0.18 * g
                    f *= 1 - 0.6 * g
                if s > start:
                    v = (s - start) / max(1e-6, total - start)
                    p *= max(0.03, max(0.0, 1 - v) ** 1.1)
                    f *= 1.8
            elif kind == "na":
                if u < 0.8:
                    p = body * 0.75 + (0.98 - body * 0.75) * (u / 0.8) ** 1.3
                    p += (0.7 - body) * math.exp(-s / zone) * 0.5
                    f *= 0.85
                else:
                    v = (u - 0.8) / 0.2
                    p = 0.98 * max(0.0, 1 - v) ** 1.3 + 0.03
                    f *= 1.0 - 0.3 * (1 - v)
            elif kind == "dot":
                p = 0.35 + 0.55 * (u ** 0.6) * (1 - 0.6 * max(0, (u - 0.8) / 0.2))
                f *= 0.5
            p *= 1 + 0.04 * math.sin(phase + s / (size * 0.3))
            if prev is not None:
                t += dist(prev, (x, y)) / max(0.3, speed * f)
            prev = (x, y)
            # Hand tremor: a hair across the line.
            jx = self.wobble * size * 0.02 * math.sin(phase * 2 + s * 0.9)
            out.append((x + jx, y))
            press.append(min(1.0, max(0.02, p)))
            times.append(t)

        hold = 0.0 if kind in ("dot",) else rng.uniform(0.01, 0.04)
        if kind == "dot":
            hold = 0.04
        self.sheet.add(out, press, times, self.brush, self.scale, ink=self.ink, strength=self.strength,
                       load=load, hold=hold, after=rng.uniform(0.12, 0.3))

    def column(self, glyphs, x, y, pitch, kana_flags=None):
        """Writes glyphs top to bottom, each box `size` wide, starting at (x, y)."""
        for i, g in enumerate(glyphs):
            if g is None:
                continue
            kana = kana_flags[i] if kana_flags else False
            self.char(g, x, y + i * pitch, kana=kana)


def seal(sheet, glyphs, x, y, size, rows=None):
    """A square vermilion seal with the characters cut out (白文). `glyphs` are written right
    to left in columns; (x, y) is the seal's top-left."""
    brush, scale = pick_brush(size / 3.2)
    n = max(3, int(size / (BRUSHES[brush][0] * scale * 0.5)))
    # Ink the square in overlapping passes, a little past its edges.
    for i in range(n + 1):
        yy = y + size * (-0.04 + 1.08 * i / n)
        pts = [(x - size * 0.06, yy), (x + size * 1.06, yy + size * 0.01)]
        line = resample(pts, 0.05)
        press = [0.85] * len(line)
        times = [k * 0.05 / 6 for k in range(len(line))]
        sheet.add([(a, b) for a, b, _ in line], press, times, brush, scale, ink="zhusha", strength=0.9,
                  load=0.6 if i % 2 == 0 else None, altitude=1.2, after=0.05)
    sheet.rest(25)
    # Trim the edges square.
    r = size * 0.18
    ring = [(x - r, y - r), (x + size + r, y - r), (x + size + r, y + size + r), (x - r, y + size + r), (x - r, y - r)]
    sheet.erase(ring, r * 0.98)
    # Cut the characters.
    cols = len(glyphs)
    pad = size * 0.11
    cw = (size - 2 * pad) / cols
    for c, g in enumerate(glyphs):
        cx = x + size - pad - (c + 1) * cw
        for s in g:
            pts = [(cx + u * cw * 1.0, y + pad + v * (size - 2 * pad)) for u, v in s]
            sheet.erase(resample(pts, 0.03) and [(a, b) for a, b, _ in resample(pts, 0.03)], size * 0.028)
