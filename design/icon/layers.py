#!/usr/bin/env python3
"""给 render.swift 准备两张输入图层（SVG）：

  paper.svg              宣纸底纹
  inkmask[-square].svg   瓷沿上逼墨的那一道，黑色画在透明底上

坐标是 1024 画布坐标，和 render.swift 的世界坐标 x/y 一致（圆砚外径 R=340，圆心在画布中心）。
用法：python3 layers.py <输出目录> [round|square]
"""
import math
import os
import sys

from inkbrush import FILTERS, stroke, taper, xuan_paper

CX, CY = 512, 512
R = 340  # 圆砚外径，和 render.swift 里的 R 保持一致


def arc_bezier(r, a0, a1):
    """以画布中心为圆心、半径 r 的一段圆弧，用一段三次贝塞尔近似（角度单位：度，顺时针为正）。"""
    a0, a1 = math.radians(a0), math.radians(a1)
    k = 4 / 3 * math.tan((a1 - a0) / 4)
    p0 = (CX + r * math.cos(a0), CY + r * math.sin(a0))
    p3 = (CX + r * math.cos(a1), CY + r * math.sin(a1))
    p1 = (p0[0] - k * r * math.sin(a0), p0[1] + k * r * math.cos(a0))
    p2 = (p3[0] + k * r * math.sin(a1), p3[1] - k * r * math.cos(a1))
    return [p0, p1, p2, p3]


BRUSH = dict(k=220, load=1.0, solid=0.34, dry_start=0.30, dry_rate=1.45,
             body_end=0.50, body_w=0.86, body_fade=0.24)

out = sys.argv[1]
shape = sys.argv[2] if len(sys.argv) > 2 else "round"
os.makedirs(out, exist_ok=True)

head = '<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">\n'

paper_defs, paper = xuan_paper()
with open(os.path.join(out, "paper.svg"), "w") as f:
    f.write(head + f"<defs>{paper_defs}</defs>\n{paper}\n</svg>\n")

if shape == "square":
    # 方盘：沿右侧盘沿竖着刮下来的一笔
    st = stroke(19, [(956, 236), (978, 400), (976, 620), (948, 828)], 92, taper(head=0.12, power=2.2), **BRUSH)
else:
    # 圆砚：沿瓷沿右侧刮出的一道弧，起笔在右上，往下拖出飞白
    st = stroke(19, arc_bezier(0.865 * R, -78, 72), 0.25 * R, taper(head=0.12, power=2.2), **BRUSH)

ink = ['<g fill="#000" filter="url(#fiber)">', f'<path d="{st["body"]}"/>']
ink += [f'<path d="{d}" fill-opacity="{a:.2f}"/>' for a, d in st["paths"]]
ink.append("</g>")
with open(os.path.join(out, "inkmask.svg" if shape == "round" else "inkmask-square.svg"), "w") as f:
    f.write(head + f"<defs>{FILTERS}</defs>\n" + "\n".join(ink) + "\n</svg>\n")
print("ok")
