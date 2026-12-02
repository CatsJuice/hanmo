"""程序化毛笔墨迹：给定一条脊线和笔头宽度曲线，模拟一束笔毛走过纸面。

笔头由几百根笔毛组成，按簇分组。同一簇一起蘸墨、一起变干，所以飞白是
一缕一缕断开的；边缘的簇含墨少、先干。每一缕两端收尖。另有一块实心的
笔肚保证浓墨段是实的，外缘交给笔毛去毛糙。

只用标准库，输出 SVG 路径；纸纹和墨迹图层由 layers.py 拼成 SVG。
"""
import math
import random


class Noise1D:
    """一维值噪声，多倍频叠加，输出约在 [-1, 1]。"""

    def __init__(self, r, octaves=3):
        self.tabs = [[r.uniform(-1, 1) for _ in range(256)] for _ in range(octaves)]

    def __call__(self, x):
        total, amp, norm = 0.0, 1.0, 0.0
        for i, tab in enumerate(self.tabs):
            xi = x * (2**i)
            i0 = math.floor(xi)
            f = xi - i0
            f = f * f * (3 - 2 * f)
            a, b = tab[i0 % 256], tab[(i0 + 1) % 256]
            total += amp * (a + (b - a) * f)
            norm += amp
            amp *= 0.5
        return total / norm


# ---- 笔头宽度曲线 -----------------------------------------------------------

def taper(head=0.10, power=2.0):
    """撇、横一类：起笔圆钝，收笔出锋成尖。"""
    def w(t):
        if t < head:
            k = (head - t) / head
            return math.sqrt(max(0.0, 1 - k * k)) * 0.98
        s = (t - head) / (1 - head)
        return (1 - s**power) ** 1.05
    return w


# ---- 笔画 -------------------------------------------------------------------

def _bez(P, t):
    u = 1 - t
    return (u**3 * P[0][0] + 3 * u * u * t * P[1][0] + 3 * u * t * t * P[2][0] + t**3 * P[3][0],
            u**3 * P[0][1] + 3 * u * u * t * P[1][1] + 3 * u * t * t * P[2][1] + t**3 * P[3][1])


def _poly(left, right):
    pts = left + right[::-1]
    return "M " + " L ".join(f"{x:.1f} {y:.1f}" for x, y in pts) + " Z"


def stroke(seed, P, w_max, profile, *, n=420, k=230, clumps=8,
           load=1.0, solid=0.22, dry_start=0.24, dry_rate=1.45,
           body_end=0.52, body_w=0.84, body_fade=0.20, min_run=14,
           start_ragged=0.10):
    """返回 {'paths': [(alpha, d)], 'body': d|None, 'pts': [(x, y, w)]}。

    load      整体含墨量，<1 越干
    solid     t 小于这个值时所有笔毛都着墨（会乘上 load）
    dry_start 从哪儿开始耗墨，dry_rate 耗得多快
    body_*    实心笔肚的长度、宽度比例、从哪儿开始收窄
    """
    rng = random.Random(seed)
    samples = []
    for i in range(n + 1):
        t = i / n
        x, y = _bez(P, t)
        ta, tb = max(0.0, t - 1e-3), min(1.0, t + 1e-3)
        (xa, ya), (xb, yb) = _bez(P, ta), _bez(P, tb)
        dx, dy = xb - xa, yb - ya
        L = math.hypot(dx, dy) or 1
        samples.append((t, x, y, -dy / L, dx / L, w_max * profile(t)))

    cls = []
    for j in range(clumps):
        c = -1 + 2 * (j + rng.uniform(0.2, 0.8)) / clumps
        cls.append({"c": c, "load": rng.uniform(0.7, 1.25) * (1.15 - 0.55 * c * c),
                    "nz": Noise1D(rng, 3), "phase": rng.uniform(0, 200),
                    "drift": rng.uniform(-0.05, 0.05)})

    paths, pts = [], []
    solid_t = solid * min(1.0, load)
    for _ in range(k):
        cl = rng.choice(cls)
        o = cl["c"] + rng.gauss(0, 0.05)
        ld = cl["load"] * rng.uniform(0.85, 1.12) * load
        use = rng.uniform(1.0, 1.4)
        nz, wob = Noise1D(rng, 3), Noise1D(rng, 2)
        phase = rng.uniform(0, 200)
        alpha = rng.uniform(0.82, 1.0)
        thick0 = rng.uniform(0.7, 1.7) * max(0.6, (w_max / 250) ** 0.5)
        t_start = abs(o) ** 3 * start_ragged * rng.uniform(0.0, 0.9)
        run = []

        def flush():
            m = len(run)
            if m >= min_run:
                ri, ro = 4, max(3, min(18, m // 3))
                L, R = [], []
                for i, (cx, cy, nx, ny, th) in enumerate(run):
                    kk = min(1.0, (i + 1) / ri, (m - i) / ro)
                    h = th * (0.15 + 0.85 * kk)
                    L.append((cx + nx * h, cy + ny * h))
                    R.append((cx - nx * h, cy - ny * h))
                    pts.append((cx, cy, h))
                paths.append((alpha, _poly(L, R)))
            run.clear()

        for (t, x, y, nx, ny, w) in samples:
            if t < t_start:
                continue
            dry_t = max(0.0, t - dry_start)
            ink = ld - use * (dry_t * dry_rate) ** 1.3
            ink += 0.48 * cl["nz"](cl["phase"] + t * 2.6) + 0.10 * nz(phase + t * 12.0)
            wet = ink > 0.36 or t < solid_t
            lat = o * (1 + 0.12 * t) + cl["drift"] * t + 0.025 * wob(phase + t * 1.5)
            lat = max(-1.05, min(1.05, lat))
            cx, cy = x + nx * lat * w / 2, y + ny * lat * w / 2
            th = thick0 * (0.5 + 0.5 * min(1, w / (w_max * 0.5)))
            th *= max(0.5, min(1.0, ink + 0.25)) if t > solid_t else 1.0
            if wet and w > 0.6:
                run.append((cx, cy, nx, ny, th))
            else:
                flush()
        flush()

    body = None
    if body_end > 0 and body_w > 0:
        L, R = [], []
        for (t, x, y, nx, ny, w) in samples:
            if t > body_end:
                break
            ww = w * body_w * max(0.0, 1 - max(0, t - body_fade) / max(1e-3, body_end - body_fade)) / 2
            L.append((x + nx * ww, y + ny * ww))
            R.append((x - nx * ww, y - ny * ww))
            pts.append((x, y, 6.0))
        body = _poly(L, R)
    return {"paths": paths, "body": body, "pts": pts}


# ---- 纸 ---------------------------------------------------------------------

FILTERS = """
    <filter id="fiber" x="-5%" y="-5%" width="110%" height="110%">
      <feTurbulence type="fractalNoise" baseFrequency="0.025" numOctaves="2" seed="5" result="n"/>
      <feDisplacementMap in="SourceGraphic" in2="n" scale="3" xChannelSelector="R" yChannelSelector="G" result="d"/>
      <feGaussianBlur in="d" stdDeviation="0.5"/>
    </filter>"""


def xuan_paper(color="#efeae0"):
    return f"""
    <filter id="paper" x="0" y="0" width="100%" height="100%">
      <feTurbulence type="fractalNoise" baseFrequency="0.006 0.02" numOctaves="4" seed="7" result="fib"/>
      <feColorMatrix in="fib" type="matrix" values="0 0 0 0 0.50  0 0 0 0 0.45  0 0 0 0 0.38  0 0 0 0.16 -0.04" result="fibc"/>
      <feTurbulence type="fractalNoise" baseFrequency="0.85" numOctaves="2" seed="3" result="grain"/>
      <feColorMatrix in="grain" type="matrix" values="0 0 0 0 0.4  0 0 0 0 0.36  0 0 0 0 0.3  0 0 0 0.08 0" result="grainc"/>
      <feMerge><feMergeNode in="SourceGraphic"/><feMergeNode in="fibc"/><feMergeNode in="grainc"/></feMerge>
    </filter>""", f'<rect width="1024" height="1024" fill="{color}" filter="url(#paper)"/>'
