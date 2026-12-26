"""Makes the pictures of the seal and the paste box that the app shows.

They are modelled and ray traced in Blender (render_art.py). This draws what is painted on the box
(the cobalt vine), runs Blender, and shrinks its renders to the size the app keeps.

    python make_art.py [--keep <dir for masks and full-size renders>]

Needs pillow, and Blender 4.2 or later.
"""
import json
import math
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

HERE = Path(__file__).resolve().parent
OUT = HERE.parent.parent / "apps/ios/Hanmo/Seals"
BLENDER = shutil.which("blender") or "/Applications/Blender.app/Contents/MacOS/Blender"


def canvas(w, h):
    return Image.new("L", (int(w), int(h)), 0)


def polyline(draw, pts, width, fill=255):
    draw.line([(float(x), float(y)) for x, y in pts], fill=fill, width=max(1, int(round(width))), joint="curve")


def paint():
    """青花缠枝纹: the vine painted round the box's rim. The picture spans the whole box."""
    S = 1536
    c = S / 2
    R = S / 2
    img = canvas(S, S)
    d = ImageDraw.Draw(img)

    def pt(rr, a):
        return (c + rr * R * math.cos(a), c + rr * R * math.sin(a))
    for rr, wd in ((0.965, 9), (0.94, 4), (0.775, 8)):
        d.ellipse([c - rr * R, c - rr * R, c + rr * R, c + rr * R], outline=255, width=wd)
    turns = 8
    mid, sway = 0.862, 0.03
    stem = [pt(mid + sway * math.sin(a * turns), a) for a in [i / 600 * 2 * math.pi for i in range(602)]]
    polyline(d, stem, 9)
    for i in range(turns * 2):
        a = (i + 0.5) * math.pi / turns
        out = 1 if i % 2 == 0 else -1
        root = pt(mid + sway * out, a)
        curl = []
        for k in range(60):
            u = k / 59
            rad = R * 0.047 * (1 - u * 0.8)
            ang = a + out * (1.2 + u * 5.4)
            curl.append((root[0] - out * math.cos(a) * R * 0.012 + rad * math.cos(ang), root[1] - out * math.sin(a) * R * 0.012 + rad * math.sin(ang)))
        polyline(d, curl, 7)
        for off, sgn in ((0.3, 1), (0.7, -1)):
            la = a + (off - 0.5) * math.pi / turns * 1.1
            base = pt(mid + sway * math.sin(la * turns), la)
            ang = la + math.pi / 2 + sgn * 0.6
            leaf = canvas(74, 30)
            ImageDraw.Draw(leaf).ellipse([0, 4, 73, 25], fill=255)
            leaf = leaf.rotate(-math.degrees(ang), expand=True, resample=Image.BICUBIC)
            img.paste(leaf, (round(base[0] + 32 * math.cos(ang) - leaf.width / 2), round(base[1] + 32 * math.sin(ang) - leaf.height / 2)), leaf)
        if out == 1:
            fx, fy = pt(mid - 0.05, a)
            for k in range(5):
                ang = a + k * 2 * math.pi / 5
                d.ellipse([fx + 19 * math.cos(ang) - 14, fy + 19 * math.sin(ang) - 14, fx + 19 * math.cos(ang) + 14, fy + 19 * math.sin(ang) + 14], fill=255)
            d.ellipse([fx - 7, fy - 7, fx + 7, fy + 7], fill=0)
    return img.filter(ImageFilter.GaussianBlur(2.2))


SEALS = ("hanmo", "changle", "xinhua", "bingxin", "ningjing", "jixiang", "ruyi")
BLANKS = {"blank": (384, 384), "blank-tall": (192, 384)}


def face_art(full, name):
    """The seal held to show its face: the picture of it bare, whole, and of it with paste on,
    cut down to the face, with where that piece and the print's corners sit in the whole."""
    bare = Image.open(full / f"face-{name}.png")
    on = Image.open(full / f"face-{name}-on.png")
    corners = json.loads((full / f"face-{name}.json").read_text())["corners"]
    # Down to the stone, square, so that it fills what the app gives it.
    l, t, r, b = bare.getchannel("A").point(lambda a: 255 if a > 8 else 0).getbbox()
    side = round(max(r - l, b - t) * 1.06)
    x, y = (l + r - side) // 2, (t + b - side) // 2
    corners = [[(c[0] * bare.width - x) / side, (c[1] * bare.height - y) / side] for c in corners]
    size = (400, 400)
    bare = bare.crop((x, y, x + side, y + side)).resize(size, Image.LANCZOS)
    on = on.crop((x, y, x + side, y + side)).resize(size, Image.LANCZOS)
    pad = 0.035
    x0, x1 = min(c[0] for c in corners) - pad, max(c[0] for c in corners) + pad
    y0, y1 = min(c[1] for c in corners) - pad, max(c[1] for c in corners) + pad
    box = (max(0, int(x0 * size[0])), max(0, int(y0 * size[1])), min(size[0], math.ceil(x1 * size[0])), min(size[1], math.ceil(y1 * size[1])))
    bare.save(OUT / f"face-{name}.png", optimize=True)
    on.crop(box).save(OUT / f"face-{name}-on.png", optimize=True)
    (OUT / f"face-{name}.json").write_text(json.dumps({
        "corners": corners,
        "on": [box[0] / size[0], box[1] / size[1], (box[2] - box[0]) / size[0], (box[3] - box[1]) / size[1]],
    }))
    print("wrote", OUT / f"face-{name}.png", size, box)


def main():
    keep = Path(sys.argv[sys.argv.index("--keep") + 1]) if "--keep" in sys.argv else None
    work = keep or Path(tempfile.mkdtemp())
    masks, full = work / "masks", work / "full"
    masks.mkdir(parents=True, exist_ok=True)
    full.mkdir(parents=True, exist_ok=True)
    paint().save(masks / "paint.png")
    for name in SEALS:
        shutil.copy(OUT / f"{name}.png", masks / f"{name}.png")
    # The faces with nothing cut in them: all of the stone stands.
    for name, size in BLANKS.items():
        Image.new("L", size, 255).save(masks / f"{name}.png")

    subprocess.run([BLENDER, "-b", "--factory-startup", "-P", str(HERE / "render_art.py"), "--", str(masks), str(full)], check=True)

    for name, shrink in (("stone-top.png", 0.6), ("stone-top-tall.png", 0.6), ("stone-side.png", 0.5), ("paste-box.png", 0.42)):
        img = Image.open(full / name)
        img = img.resize((round(img.width * shrink), round(img.height * shrink)), Image.LANCZOS)
        img.save(OUT / name, optimize=True)
        print("wrote", OUT / name, img.size)
    for name in SEALS + tuple(BLANKS):
        face_art(full, name)
    # The stone as a shape to turn goes as it is: a picture to wrap round it and its corners.
    for name in ("stone-model", "stone-model-tall"):
        for kind in ("png", "bin"):
            shutil.copy(full / f"{name}.{kind}", OUT / f"{name}.{kind}")
    if not keep:
        shutil.rmtree(work)


if __name__ == "__main__":
    main()
