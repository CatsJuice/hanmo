"""Bakes the faces of the seals that come with the app: white where the stone is left standing
(and so carries the paste), black where it is cut away.

They go to apps/ios/Hanmo/Seals as PNGs, and the first three to faces.js as well, data URLs and
all, so the prototype can read their pixels when opened straight from disk.

    python3 make_faces.py /path/to/chongxi_seal.otf      (needs Pillow)
"""
import base64
import io
import json
import random
import sys
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

FONT = sys.argv[1]
S = 384  # the long side of a face, in pixels; set for each run below

# name, text, 白文 (cut-in letters), columns, rows, width : height
FACES = [
    ("hanmo", "翰墨之印", True, 2, 2, 1.0),
    ("changle", "長樂未央", False, 2, 2, 1.0),
    ("xinhua", "心畫", False, 1, 2, 0.5),
    ("bingxin", "一片冰心", False, 2, 2, 1.0),
    ("ningjing", "寧靜致遠", True, 2, 2, 1.0),
    ("jixiang", "吉祥", True, 1, 2, 0.5),
    ("ruyi", "如意", False, 1, 2, 0.5),
]


def glyph(ch: str, w: int, h: int) -> Image.Image:
    """One character, stretched to fill its cell the way a seal carver fits it to the stone."""
    f = ImageFont.truetype(FONT, 400)
    im = Image.new("L", (640, 640), 0)
    ImageDraw.Draw(im).text((320, 320), ch, font=f, fill=255, anchor="mm")
    im = im.crop(im.getbbox())
    # Fill the cell, but never pull a character more than 1.6 times out of its own shape.
    sx, sy = w / im.width, h / im.height
    k = max(sx, sy) / min(sx, sy)
    if k > 1.6:
        if sx > sy:
            sx = sy * 1.6
        else:
            sy = sx * 1.6
    return im.resize((max(1, round(im.width * sx)), max(1, round(im.height * sy))), Image.LANCZOS)


def face(text: str, white: bool, cols: int, rows: int, aspect: float, seed: int) -> Image.Image:
    w, h = (round(S * aspect), S) if aspect < 1 else (S, round(S / aspect))
    rim = round(S * 0.035)
    pad = round(S * (0.085 if white else 0.075))
    letters = Image.new("L", (w, h), 0)
    cw, ch = (w - 2 * pad) / cols, (h - 2 * pad) / rows
    gap = S * 0.022
    for i, c in enumerate(text):
        col, row = cols - 1 - i // rows, i % rows  # columns run right to left
        g = glyph(c, round(cw - 2 * gap), round(ch - 2 * gap))
        x = pad + col * cw + (cw - g.width) / 2
        y = pad + row * ch + (ch - g.height) / 2
        letters.paste(g, (round(x), round(y)), g)
    if white:
        stone = ImageChops.invert(letters)
    else:
        stone = letters
        d = ImageDraw.Draw(stone)
        d.rectangle([0, 0, w - 1, h - 1], outline=255, width=rim)
    # The knife leaves nothing square: round every corner a little, then chip the edge.
    stone = stone.filter(ImageFilter.GaussianBlur(S * 0.006)).point(lambda v: 255 if v > 118 else 0)
    rnd = random.Random(seed)
    d = ImageDraw.Draw(stone)
    for _ in range(26):
        side = rnd.randrange(4)
        t = rnd.random()
        r = rnd.uniform(0.006, 0.022) * S
        x, y = [(t * w, 0), (t * w, h), (0, t * h), (w, t * h)][side]
        d.ellipse([x - r, y - r * 0.7, x + r, y + r * 0.7], fill=0)
    corner = round(S * 0.03)
    mask = Image.new("L", (w, h), 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, w - 1, h - 1], radius=corner, fill=255)
    return ImageChops.multiply(stone, mask).filter(ImageFilter.GaussianBlur(0.7))


def bake(side: int, faces):
    global S
    S = side
    return [(name, text, white, face(text, white, cols, rows, aspect, 7 + n))
            for n, (name, text, white, cols, rows, aspect) in enumerate(faces)]


here = Path(__file__).resolve().parent
app = here.parents[1] / "apps/ios/Hanmo/Seals"
app.mkdir(exist_ok=True)
for name, text, white, im in bake(512, FACES):
    im.save(app / f"{name}.png", "PNG", optimize=True)
    print(name, im.size)

out = []
for name, text, white, im in bake(384, FACES[:3]):
    buf = io.BytesIO()
    im.save(buf, "PNG", optimize=True)
    out.append({
        "id": name, "text": text, "kind": "白文" if white else "朱文",
        "w": im.width, "h": im.height,
        "src": "data:image/png;base64," + base64.b64encode(buf.getvalue()).decode(),
    })

(here / "faces.js").write_text(
    "// Made by make_faces.py from 崇羲篆體 (CC BY-ND 3.0 TW, 中央研究院). Do not edit.\n"
    "window.SEAL_FACES = " + json.dumps(out, ensure_ascii=False) + ";\n", encoding="utf-8")
