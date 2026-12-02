#!/usr/bin/env python3
"""Writes the stroke scripts for the sample works that come with the app.

    python3 design/samples/make_scripts.py --hanzi graphics.txt --kanjivg kanjivg/ --out scripts/

See README.md in this folder for where the data comes from and how the scripts are baked.
"""

import argparse
import math

from strokes import Glyphs, Hand, Sheet, seal
import paintings
import letters

SAMPLES = []


def sample(fn):
    SAMPLES.append(fn)
    return fn


def vertical_text(hand, glyphs, text, right, top, pitch_y, pitch_x, per_column):
    """Text in columns from right to left."""
    for i, ch in enumerate(text):
        col, row = divmod(i, per_column)
        x = right - col * pitch_x - hand.size
        hand.char(glyphs.hanzi(ch), x, top + row * pitch_y)


def signature(sheet, glyphs, text, x, y, size, seal_size=None, seal_chars="翰墨", pitch=1.1):
    """A small column of text with the seal under it."""
    hand = Hand(sheet, size, weight=0.075, load=0.7, dip_every=3, pace=1.3)
    for i, ch in enumerate(text):
        hand.char(glyphs.hanzi(ch), x, y + i * size * pitch)
    if seal_size:
        sx = x + size / 2 - seal_size / 2
        sy = y + len(text) * size * pitch + size * 0.4
        seal(sheet, [glyphs.hanzi(c) for c in seal_chars], sx, sy, seal_size)


@sample
def jingyesi(g):
    s = Sheet("jingyesi", "静夜思", "banshu", 34, 100, age=10, seed=11)
    hand = Hand(s, 8.0, weight=0.08, load=0.66, dip_every=2)
    vertical_text(hand, g, "床前明月光疑是地上霜举头望明月低头思故乡", right=29.5, top=6, pitch_y=8.8, pitch_x=11, per_column=10)
    signature(s, g, "李白静夜思", x=6.2, y=58, size=2.3, seal_size=3.2)
    return s


@sample
def yong(g):
    s = Sheet("yong", "永", "banshu", 50, 50, guide={"style": "mi", "rows": 1, "cols": 1, "margin": 0.06}, age=60, seed=3)
    hand = Hand(s, 36, weight=0.075, load=0.62, brush="dou", pace=0.9)
    hand.char(g.hanzi("永"), 7, 6.5)
    return s


@sample
def fu(g):
    s = Sheet("fu", "福", "sajin", 50, 50, age=40, seed=8)
    hand = Hand(s, 36, weight=0.068, load=0.58, brush="dou", pace=0.95, strength=0.95)
    hand.char(g.hanzi("福"), 7, 6)
    return s


@sample
def qianziwen(g):
    # 6 columns of 4 in the sheet's 田字格, read from the right.
    w, h, margin = 46, 34, 0.06
    m = margin * min(w, h)
    cols, rows = 6, 4
    cw, ch = (w - 2 * m) / cols, (h - 2 * m) / rows
    s = Sheet("qianziwen", "千字文 · 临习", "maobian", w, h,
              guide={"style": "tian", "rows": rows, "cols": cols, "margin": margin}, age=100, seed=21)
    size = min(cw, ch) * 0.78
    hand = Hand(s, size, weight=0.08, load=0.6, dip_every=2, pace=1.1)
    text = "天地玄黄宇宙洪荒日月盈昃辰宿列张寒来暑往秋收冬藏"
    for i, c in enumerate(text):
        col, row = divmod(i, rows)
        x = w - m - (col + 1) * cw + (cw - size) / 2
        y = m + row * ch + (ch - size) / 2
        hand.char(g.hanzi(c), x, y)
    return s


@sample
def haiku(g):
    s = Sheet("furuike", "古池や", "shu", 34, 69, age=50, seed=5)
    hand = Hand(s, 5.6, weight=0.075, load=0.75, dip_every=1, pace=1.25)
    lines = [("古池や", 6.0), ("蛙飛び込む", 13.0), ("水の音", 22.0)]
    kana = set("やびむのこ")
    x = 34 - 6.5 - 5.6
    for text, top in lines:
        for i, c in enumerate(text):
            hand.char(g.kanjivg(c), x, top + i * 6.3, kana=c in kana)
        x -= 7.6
    sig = Hand(s, 2.4, weight=0.075, load=0.7, dip_every=2, pace=1.4)
    for i, c in enumerate("芭蕉"):
        sig.char(g.kanjivg(c), 5.2, 46 + i * 2.7)
    seal(s, [g.hanzi(c) for c in "翰墨"], 5.0, 52.6, 2.8)
    return s


@sample
def hangul(g):
    s = Sheet("goyo", "고요", "shu", 33, 33, age=80, seed=9)
    hand = Hand(s, 12, weight=0.085, load=0.65, dip_every=1, pace=0.9, ink="huaqing", strength=0.8)
    hand.char(letters.HANGUL["고"], 4.2, 9.5)
    hand.char(letters.HANGUL["요"], 16.8, 9.5)
    seal(s, [g.hanzi(c) for c in "翰墨"], 26.5, 25.5, 2.6)
    return s


@sample
def english(g):
    s = Sheet("still-water", "Still Water", "banshu", 46, 34, age=70, seed=13)
    cap = 36 / letters.line_width("STILL WATER")
    for i, line in enumerate(("STILL WATER", "RUNS DEEP")):
        letters.write_line(s, line, x=(46 - letters.line_width(line) * cap) / 2, y=9.0 + i * cap * 1.55, cap=cap, weight=0.1)
    seal(s, [g.hanzi(c) for c in "翰墨"], 37.4, 26.0, 2.6)
    return s


@sample
def bamboo(g):
    s = Sheet("bamboo", "墨竹", "sheng", 34, 69, drying=0.4, age=20, seed=17)
    paintings.bamboo(s)
    signature(s, g, "竹报平安", x=4.6, y=42.0, size=2.4, seal_size=2.8)
    return s


@sample
def mountains(g):
    s = Sheet("mountains", "远山", "sheng", 100, 34, drying=0.3, age=0, seed=29)
    paintings.mountains(s)
    signature(s, g, "远山如黛", x=89.0, y=1.8, size=2.0, seal_size=2.3)
    return s


@sample
def plum(g):
    s = Sheet("plum", "梅", "banshu", 69, 46, drying=0.45, age=30, seed=31)
    paintings.plum(s)
    signature(s, g, "暗香浮动", x=60.0, y=4.5, size=2.4, seal_size=2.8)
    return s


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--hanzi", required=True, help="Make Me a Hanzi graphics.txt")
    ap.add_argument("--kanjivg", required=True, help="folder of KanjiVG svg files")
    ap.add_argument("--out", required=True)
    ap.add_argument("--only", help="comma-separated slugs")
    args = ap.parse_args()
    glyphs = Glyphs(args.hanzi, args.kanjivg)
    only = set(args.only.split(",")) if args.only else None
    for fn in SAMPLES:
        sheet = fn(glyphs)
        if only and sheet.slug not in only:
            continue
        sheet.save(args.out)
        print(f"{sheet.slug}: {len(sheet.ops)} ops")


if __name__ == "__main__":
    main()
