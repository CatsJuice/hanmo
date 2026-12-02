"""Ink paintings for the samples: bamboo, a far landscape, plum blossom. All in centimetres."""

import math

from strokes import BRUSHES, resample, bezier


def paint(sheet, pts, press, speed, brush, width, *, ink="black", strength=0.85, load=None, altitude=1.1,
          azimuth=None, hold=0.0, after=0.15, step=0.12):
    """One brush stroke along `pts`. `press(u)` gives the press at fraction u of the way, and
    `width` is the brush's full width in cm (the brush is scaled to reach it)."""
    line = resample(pts, step)
    total = max(line[-1][2], 1e-6)
    scale = width / BRUSHES[brush][0]
    t = 0.0
    out, pr, times = [], [], []
    prev = None
    for x, y, s in line:
        if prev is not None:
            t += math.hypot(x - prev[0], y - prev[1]) / speed
        prev = (x, y)
        out.append((x, y))
        pr.append(press(min(1.0, s / total)))
        times.append(t)
    if azimuth is None:
        # Lay the handle across the line, so a tilted brush sweeps with its side.
        dx, dy = pts[-1][0] - pts[0][0], pts[-1][1] - pts[0][1]
        n = math.hypot(dx, dy) or 1
        azimuth = (-dy / n, dx / n)
    sheet.add(out, pr, times, brush, scale, ink=ink, strength=strength, load=load, altitude=altitude,
              azimuth=azimuth, hold=hold, after=after)


def curve(a, b, bow, n=16):
    """A gentle arc from a to b, bowed sideways by `bow` (fraction of its length)."""
    mx, my = (a[0] + b[0]) / 2, (a[1] + b[1]) / 2
    dx, dy = b[0] - a[0], b[1] - a[1]
    c = (mx - dy * bow, my + dx * bow)
    return bezier(a, ((a[0] + 2 * c[0]) / 3, (a[1] + 2 * c[1]) / 3), ((b[0] + 2 * c[0]) / 3, (b[1] + 2 * c[1]) / 3), b, n)


def polar(origin, angle, dist):
    return (origin[0] + dist * math.cos(math.radians(angle)), origin[1] + dist * math.sin(math.radians(angle)))


# MARK: - Bamboo

def bamboo(s):
    rng = s.rng

    def stalk(x0, x1, nodes, width, strength):
        """Segments from the bottom up, a gap at each node, then the dark node marks."""
        def xat(y):
            v = (y - nodes[0]) / (nodes[-1] - nodes[0])
            return x0 + (x1 - x0) * v + 0.6 * math.sin(v * 2.4)
        for i in range(len(nodes) - 1):
            ya, yb = nodes[i] - 0.3, nodes[i + 1] + 0.3
            a, b = (xat(ya), ya), (xat(yb), yb)
            paint(s, curve(a, b, rng.uniform(-0.01, 0.01)),
                  lambda u: 0.62 + 0.3 * math.exp(-u / 0.04) + 0.22 * math.exp(-(1 - u) / 0.05),
                  speed=rng.uniform(11, 14), brush="dakai", width=width / 0.66, strength=strength,
                  load=rng.uniform(0.7, 0.8), hold=0.05, after=0.1)
        for y in nodes[1:-1]:
            x = xat(y)
            w = width * 0.55
            paint(s, curve((x - w, y + 0.05), (x + w, y - 0.05), -0.12),
                  lambda u: 0.55 + 0.35 * math.sin(math.pi * u),
                  speed=5, brush="zhongkai", width=width * 0.32, strength=0.95, load=0.75, hold=0.03, after=0.05)
        return xat

    def leaf(origin, angle, size, strength):
        tip = polar(origin, angle, size)
        start = polar(origin, angle, size * 0.06)
        pts = curve(start, tip, rng.uniform(-0.1, 0.1))
        paint(s, pts, lambda u: (0.25 + 0.75 * (u / 0.18)) if u < 0.18 else max(0.02, max(0.0, 1 - (u - 0.18) / 0.82) ** 1.1),
              speed=rng.uniform(16, 22), brush="dakai", width=size * 0.2, strength=strength,
              load=rng.uniform(0.7, 0.8), hold=0.02, after=0.08)

    def branch(points, width, strength=0.95):
        for a, b in zip(points, points[1:]):
            paint(s, curve(a, b, rng.uniform(-0.04, 0.04)),
                  lambda u: 0.55 + 0.3 * math.exp(-u / 0.06) + 0.2 * math.exp(-(1 - u) / 0.06),
                  speed=8, brush="zhongkai", width=width, strength=strength, load=0.7, hold=0.03, after=0.05)

    # A pale stalk behind, then the main one in front.
    stalk(22.5, 26.0, [70, 61, 52.5, 44.5, 37, 30, 23.5, 18], 1.05, 0.32)
    xat = stalk(14.0, 17.0, [70, 60.5, 50.5, 41, 32, 23.5, 15.5, 8.5, -1], 1.6, 0.55)

    # Branches off the nodes.
    b1 = [(xat(32) + 0.6, 32), (21.5, 27.5), (25.5, 25.5)]
    b2 = [(xat(23.5) - 0.6, 23.5), (11.5, 19.0), (8.5, 17.5)]
    b3 = [(xat(15.5) + 0.6, 15.5), (20.0, 10.5), (22.5, 6.5)]
    for b in (b1, b2, b3):
        branch(b, 0.42)
    branch([(21.5, 27.5), (23.0, 31.0)], 0.3)

    # Leaves in fans at the branch ends: dark in front, pale behind.
    for ang in (62, 82, 104, 34):
        leaf((25.5, 25.5), ang + rng.uniform(-6, 6), rng.uniform(7.5, 9.5), 0.92)
    for ang in (115, 140, 160):
        leaf((8.5, 17.5), ang + rng.uniform(-6, 6), rng.uniform(6.5, 8.5), 0.9)
    for ang in (-25, 10, 40):
        leaf((22.5, 6.5), ang + rng.uniform(-6, 6), rng.uniform(5.5, 7.5), 0.9)
    for ang in (75, 98):
        leaf((23.0, 31.0), ang + rng.uniform(-6, 6), rng.uniform(6.0, 7.0), 0.88)
    for ang in (20, 48, 70):
        leaf((25.2, 45.0), ang + rng.uniform(-6, 6), rng.uniform(5.5, 7.0), 0.4)


# MARK: - Mountains

def mountains(s):
    rng = s.rng

    def far(x):
        return 13 + 2.0 * math.sin(x / 8.5) + 1.2 * math.sin(x / 3.7 + 1) - 6.0 * math.exp(-((x - 66) / 9) ** 2) \
            - 3 * math.exp(-((x - 50) / 6) ** 2) + 0.42 * max(0, x - 78)

    def mid(x):
        return 20.5 + 1.3 * math.sin(x / 5 + 2) - 8 * math.exp(-((x - 20) / 8) ** 2) - 3.5 * math.exp(-((x - 32) / 5) ** 2) \
            + 0.35 * max(0, x - 38)

    def ends(u, body=0.72):
        # Soft in and out, so passes that meet do not leave a hard cap.
        return body * min(1, u / 0.06, (1 - u) / 0.06) ** 0.6 + 0.03

    def wash(fn, x0, x1, rows, strength, width, load, cuts, water, spacing=0.42):
        """A mountain filled in one touch of the brush per piece: along the ridge, back a little
        lower, and on, so it never doubles over itself; as the brush empties the foot goes
        pale and broken, like mist. Pieces meet at `cuts`, where the brush narrows so their
        turns do not pile up, and nothing goes below the `water` line."""
        bounds = [x0] + list(cuts) + [x1]
        for a, b in zip(bounds, bounds[1:]):
            a -= 0.3 if a > x0 else 0
            b += 0.3 if b < x1 else 0
            pts = []
            for k in range(rows):
                xs = [a + (b - a) * i / 60 for i in range(61)]
                if k % 2:
                    xs.reverse()
                pts += [(x, min(water, fn(x) + width * 0.32 + k * width * spacing + 0.2 * math.sin(x * 0.8 + k))) for x in xs]
            # A big brush pressed lightly holds far more ink for the same line, enough to fill
            # the whole mountain in one go.
            big = width * 2.6
            light = (width / big - 0.045) / 0.955
            paint(s, pts, lambda u: light * min(1, u / 0.004) ** 0.5 + 0.02, speed=20, brush="dou", width=big,
                  strength=strength, load=load, altitude=1.15, azimuth=(0.0, 1.0), after=0.1, step=0.2)

    wash(far, -2, 102, 5, 0.2, 3.2, 0.95, cuts=(), water=21.5)
    wash(mid, -2, 54, 5, 0.42, 3.0, 0.95, cuts=(), water=27.0)

    # Dry strokes down the near slopes (披麻皴), and moss dots on the ridge.
    for i in range(14):
        x = rng.uniform(8, 36)
        y = mid(x) + rng.uniform(0.6, 3.0)
        b = (x + rng.uniform(-0.8, 0.2), y + rng.uniform(1.6, 2.8))
        paint(s, curve((x, y), b, rng.uniform(-0.1, 0.1)), lambda u: 0.45 * (1 - u) + 0.08, speed=22, brush="zhongkai",
              width=0.7, strength=0.5, load=0.3 if i % 4 == 0 else None, after=0.04)
    for i in range(12):
        x = rng.uniform(10, 34)
        y = mid(x) + rng.uniform(0.1, 0.6)
        paint(s, [(x, y), (x + 0.08, y + 0.1)], lambda u: 0.75, speed=2, brush="zhongkai", width=0.5, strength=0.9,
              load=0.7 if i % 3 == 0 else None, hold=0.04, after=0.03)

    # A low dark bank at the bottom left.
    def bank(x):
        return 30.2 - 1.6 * math.exp(-((x - 5) / 5) ** 2) + 0.18 * max(0, x - 9)
    wash(bank, -2, 17, 3, 0.5, 2.0, 0.6, cuts=(), water=40)

    # A boat on the open water, and a fisherman's rod.
    paint(s, curve((55.6, 25.4), (60.2, 25.2), 0.08), lambda u: 0.25 + 0.6 * math.sin(math.pi * u), speed=6,
          brush="zhongkai", width=0.55, strength=0.95, load=0.7, hold=0.03)
    paint(s, [(58.6, 24.3), (58.7, 25.0)], lambda u: 0.9, speed=3, brush="zhongkai", width=0.5, strength=0.95, hold=0.05)
    paint(s, curve((59.0, 24.7), (62.4, 22.2), 0.05), lambda u: 0.5 * (1 - u) + 0.05, speed=12, brush="xiaokai",
          width=0.18, strength=0.8)
    for x0, x1, y in ((52.0, 54.5, 26.4), (61.5, 64.8, 26.1), (57.0, 59.5, 27.0)):
        paint(s, [(x0, y), (x1, y)], lambda u: 0.35 * math.sin(math.pi * u) + 0.03, speed=10, brush="xiaokai",
              width=0.22, strength=0.4)

    # Birds far off.
    for x, y, w in ((70.0, 4.2, 0.9), (73.2, 5.6, 0.75), (75.0, 3.6, 0.65)):
        paint(s, [(x - w, y - w * 0.45), (x - w * 0.3, y - w * 0.1), (x, y), (x + w * 0.35, y - w * 0.15), (x + w, y - w * 0.5)],
              lambda u: 0.55 * math.sin(math.pi * u) + 0.1, speed=6, brush="xiaokai", width=0.3, strength=0.9,
              load=0.7, after=0.05)


# MARK: - Plum

def plum(s):
    rng = s.rng

    def bough(points, width, load=0.42):
        """Angular old wood in two or three runs of a not-too-wet brush, pausing at each knot,
        so the bark breaks up where the hairs run dry."""
        runs = [points[i:i + 4] for i in range(0, len(points) - 1, 3)]
        for r, run in enumerate(runs):
            pts = []
            for a, b in zip(run, run[1:]):
                pts += curve(a, b, rng.uniform(-0.06, 0.06), 8)[(1 if pts else 0):]
            taper = 1 - 0.5 * r / max(1, len(runs))
            paint(s, pts, lambda u: (0.8 - 0.25 * u) * taper + 0.1 * math.exp(-u / 0.05), speed=rng.uniform(10, 13),
                  brush="dakai", width=width / 0.8, strength=0.9, load=load, altitude=0.95, hold=0.06, after=0.08)

    def twig(a, b):
        paint(s, [a, b], lambda u: 0.6 * max(0.0, 1 - u) ** 0.7 + 0.04, speed=16, brush="zhongkai", width=0.55,
              strength=0.95, load=0.55, hold=0.03, after=0.04)

    main = [(-1, 42), (7, 36.5), (13.5, 34.5), (19.5, 28), (27, 25), (33, 19), (40, 16.5), (47, 11.5), (53, 10)]
    bough(main, 2.5, load=0.34)
    bough([(19.5, 28), (27, 32.5), (36, 34.5), (42, 38)], 1.3, load=0.3)
    bough([(33, 19), (34.5, 11), (36.5, 4.5)], 1.1, load=0.3)
    twigs = [((40, 16.5), (45, 21)), ((27, 25), (25, 17.5)), ((47, 11.5), (56, 13.5)), ((13.5, 34.5), (12.5, 27)),
             ((36, 34.5), (40, 30.5)), ((53, 10), (58.5, 6.5)), ((34.5, 11), (30.5, 7.0))]
    for a, b in twigs:
        twig(a, b)

    # Moss dots on the old wood.
    for i in range(5):
        a, b = main[rng.randrange(1, len(main) - 2)], None
        x, y = a[0] + rng.uniform(-1.5, 1.5), a[1] + rng.uniform(-1.6, -0.6)
        paint(s, [(x, y), (x + 0.1, y + 0.12)], lambda u: 0.7, speed=2, brush="zhongkai", width=0.4, strength=0.95,
              load=0.6, hold=0.02, after=0.03)

    def blossom(c, r, petals=5):
        rot = rng.uniform(0, 72)
        for k in range(petals):
            ang = rot + k * 72 + rng.uniform(-8, 8)
            p = (c[0] + r * 0.55 * math.cos(math.radians(ang)), c[1] + r * 0.55 * math.sin(math.radians(ang)))
            q = (p[0] + r * 0.25 * math.cos(math.radians(ang + 90)), p[1] + r * 0.25 * math.sin(math.radians(ang + 90)))
            paint(s, [p, q], lambda u: 0.6 + 0.35 * math.sin(math.pi * u), speed=3, brush="zhongkai", width=r * 1.05,
                  ink="zhusha", strength=0.7, load=0.8 if k == 0 else None, hold=0.06, after=0.03)

    def stamens(c, r):
        for k in range(6):
            ang = rng.uniform(0, 360)
            tip = (c[0] + r * 0.6 * math.cos(math.radians(ang)), c[1] + r * 0.6 * math.sin(math.radians(ang)))
            paint(s, [c, tip], lambda u: 0.3 * (1 - u) + 0.05, speed=8, brush="xiaokai", width=0.12, strength=0.95,
                  load=0.6 if k == 0 else None, after=0.02)
            paint(s, [tip, (tip[0] + 0.05, tip[1] + 0.05)], lambda u: 0.8, speed=1, brush="xiaokai", width=0.22,
                  strength=0.95, hold=0.04, after=0.02)

    flowers = [((45, 21), 1.25), ((25, 17.5), 1.1), ((56, 13.5), 1.2), ((12.5, 27), 1.05), ((40, 30.5), 1.15),
               ((58.5, 6.5), 1.0), ((30.5, 7.0), 1.1), ((37.5, 15.0), 1.2), ((22.5, 25.5), 1.0), ((49.5, 9.5), 1.05),
               ((35.5, 4.0), 0.95), ((43.5, 37.0), 1.1)]
    for c, r in flowers:
        blossom(c, r)
    buds = [(47.5, 23.0), (27.5, 15.0), (59.5, 14.5), (11.0, 24.5), (41.5, 28.2), (60.0, 5.0), (29.0, 5.2)]
    for i, (x, y) in enumerate(buds):
        paint(s, [(x, y), (x + 0.15, y + 0.2)], lambda u: 0.8, speed=1.5, brush="zhongkai", width=0.8, ink="zhusha",
              strength=0.75, load=0.75, hold=0.06, after=0.03)
    s.rest(4)
    for c, r in flowers:
        stamens(c, r)
