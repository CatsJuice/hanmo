"""Hand-drawn centre lines for scripts the stroke data does not cover: a little Hangul and
brush capitals. Glyphs are lists of strokes in a unit box, y down; a stroke may be a dict
with its own ending (`kind`)."""

from strokes import Hand, arc, bezier


def _join(*parts):
    pts = []
    for p in parts:
        pts += p if not pts else p[1:]
    return pts


HANGUL = {
    "고": [
        [(0.14, 0.17), (0.80, 0.15), (0.78, 0.52)],
        {"pts": [(0.49, 0.56), (0.49, 0.76)], "kind": "press"},
        [(0.05, 0.81), (0.95, 0.80)],
    ],
    "요": [
        {"pts": arc(0.5, 0.33, 0.25, 0.21, -85, -425, 40), "kind": "soft"},
        {"pts": [(0.36, 0.59), (0.36, 0.77)], "kind": "press"},
        {"pts": [(0.64, 0.59), (0.64, 0.77)], "kind": "press"},
        [(0.05, 0.82), (0.95, 0.81)],
    ],
}

# Brush capitals: advance (in cap heights) and strokes in a box that wide and one cap high.
CAPS = {
    "S": (0.62, [{"pts": _join(bezier((0.56, 0.15), (0.45, -0.01), (0.04, 0.01), (0.08, 0.27)),
                               bezier((0.08, 0.27), (0.11, 0.46), (0.56, 0.46), (0.58, 0.70)),
                               bezier((0.58, 0.70), (0.60, 0.99), (0.14, 1.03), (0.03, 0.83))), "kind": "sweep"}]),
    "T": (0.66, [[(0.0, 0.06), (0.66, 0.04)], [(0.33, 0.07), (0.34, 0.98)]]),
    "I": (0.20, [[(0.10, 0.03), (0.10, 0.97)]]),
    "L": (0.54, [[(0.10, 0.03), (0.10, 0.95), (0.56, 0.95)]]),
    "W": (1.00, [[(0.0, 0.03), (0.24, 0.97), (0.50, 0.26), (0.76, 0.97), (1.0, 0.03)]]),
    "A": (0.72, [[(0.37, 0.02), (0.02, 0.98)], {"pts": [(0.37, 0.02), (0.72, 0.98)], "kind": "press"},
                 [(0.17, 0.64), (0.57, 0.64)]]),
    "E": (0.54, [[(0.10, 0.03), (0.10, 0.97)], [(0.10, 0.03), (0.54, 0.03)], [(0.10, 0.50), (0.46, 0.50)],
                 [(0.10, 0.97), (0.56, 0.97)]]),
    "R": (0.62, [[(0.08, 0.03), (0.08, 0.97)],
                 {"pts": bezier((0.08, 0.04), (0.72, -0.02), (0.74, 0.52), (0.10, 0.50)), "kind": "soft"},
                 {"pts": [(0.30, 0.50), (0.64, 0.98)], "kind": "press"}]),
    "U": (0.66, [{"pts": _join([(0.06, 0.03), (0.06, 0.62)], bezier((0.06, 0.62), (0.06, 1.05), (0.62, 1.05), (0.62, 0.62)),
                               [(0.62, 0.62), (0.62, 0.03)]), "kind": "soft"}]),
    "N": (0.70, [[(0.06, 0.97), (0.06, 0.03)], [(0.06, 0.03), (0.64, 0.97)], [(0.64, 0.97), (0.64, 0.03)]]),
    "D": (0.68, [[(0.08, 0.03), (0.08, 0.97)],
                 {"pts": bezier((0.08, 0.03), (0.88, 0.0), (0.88, 1.0), (0.08, 0.97)), "kind": "soft"}]),
    "P": (0.58, [[(0.08, 0.03), (0.08, 0.97)],
                 {"pts": bezier((0.08, 0.04), (0.70, -0.02), (0.72, 0.56), (0.10, 0.54)), "kind": "soft"}]),
}

SPACE = 0.42
GAP = 0.17


def line_width(text):
    """Width of a line of capitals, in cap heights."""
    units = 0.0
    for i, c in enumerate(text):
        units += SPACE if c == " " else CAPS[c][0]
        if i < len(text) - 1 and c != " " and text[i + 1] != " ":
            units += GAP
    return units


def write_line(sheet, text, x, y, cap, weight=0.1):
    hand = Hand(sheet, cap, weight=weight, load=0.62, dip_every=2, pace=1.0)
    for i, c in enumerate(text):
        if c == " ":
            x += SPACE * cap
            continue
        adv, strokes = CAPS[c]
        # Letters are drawn in cap heights, so the box is one cap square.
        hand.char(strokes, x, y, w=cap, h=cap)
        x += adv * cap + (GAP * cap if i < len(text) - 1 and text[i + 1] != " " else 0)
