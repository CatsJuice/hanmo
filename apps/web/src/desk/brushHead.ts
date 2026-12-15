// Port of BrushHead in apps/ios/Hanmo/Desk/DeskObjects.swift: the head of a brush lying on its
// side, tip to the left; the handle runs off the right edge.
import type { BrushKind, RGB } from '@hanmo/core';
import { add, mod, mul, shr, u64, xor } from '../u64';

function hash01(i: number, salt: number) {
  let x = add(mul(u64(i), u64(374_761_393)), mul(u64(salt), u64(668_265_263)));
  x = mul(xor(x, shr(x, 13)), u64(1_274_126_177));
  x = xor(x, shr(x, 16));
  return mod(x, 10_000) / 10_000;
}

const shaded = (c: RGB, k: number, a = 1) =>
  `rgb(${Math.min(255, c.r * k * 255)} ${Math.min(255, c.g * k * 255)} ${Math.min(255, c.b * k * 255)} / ${a})`;

/** Drawn size of the tuft and ferrule, in CSS px. */
export function brushMetrics(kind: BrushKind, scale = 1) {
  const diameterCM = 0.35 + 0.45 * Math.pow(kind.widthCM, 0.9);
  const d = (9 + 11 * diameterCM) * scale;
  return { length: (30 + 11 * kind.tuftCM) * scale, diameter: d, ferrule: kind.widthCM > 3 ? d * 0.9 : Math.max(7, d * 0.5) };
}

export function drawBrushHead(
  ctx: CanvasRenderingContext2D,
  kind: BrushKind,
  width: number,
  height: number,
  opts: { ink?: [number, number, number]; load?: number; scale?: number } = {},
) {
  const scale = opts.scale ?? 1;
  const load = opts.load ?? 0;
  const inkRGB = opts.ink ?? [0, 0, 0];
  const ink = (a: number) => `rgb(${inkRGB[0] * 255} ${inkRGB[1] * 255} ${inkRGB[2] * 255} / ${a})`;
  const m = brushMetrics(kind, scale);
  const L = m.length, R = m.diameter / 2;
  const cy = height / 2;
  const x0 = 1.5, x1 = x0 + L;
  const cup = kind.widthCM > 3;
  const hr = cup ? R * 0.52 : Math.max(4.2, R * 0.86);
  const xh = x1 + m.ferrule;
  const pt = (fx: number, fy: number): [number, number] => [x0 + fx * L, cy + fy * R];
  ctx.clearRect(0, 0, width, height);

  // Tuft: a full belly drawn out to a point.
  const tuft = new Path2D();
  tuft.moveTo(...pt(0, 0));
  tuft.bezierCurveTo(...pt(0.2, -0.1), ...pt(0.42, -0.98), ...pt(0.66, -1.04));
  tuft.quadraticCurveTo(...pt(0.9, -1.06), ...pt(1, -0.84));
  tuft.lineTo(...pt(1, 0.84));
  tuft.quadraticCurveTo(...pt(0.9, 1.06), ...pt(0.66, 1.04));
  tuft.bezierCurveTo(...pt(0.42, 0.98), ...pt(0.2, 0.1), ...pt(0, 0));

  ctx.save();
  ctx.clip(tuft);
  let g = ctx.createLinearGradient(0, cy - R, 0, cy + R);
  g.addColorStop(0, shaded(kind.hair, 1.06));
  g.addColorStop(0.5, shaded(kind.hair, 1));
  g.addColorStop(1, shaded(kind.hair, 0.74));
  ctx.fillStyle = g;
  ctx.fill(tuft);
  // Individual hairs, gathered towards the tip.
  const strands = Math.max(18, Math.floor(R * 3.2));
  for (let i = 0; i < strands; i++) {
    const v = ((i + 0.5) / strands) * 2 - 1;
    const j = hash01(i, 1);
    ctx.beginPath();
    ctx.moveTo(...pt(1, v * 0.84));
    ctx.quadraticCurveTo(...pt(0.5 + 0.1 * j, v * 1.14), ...pt(0.02 + 0.05 * j, v * 0.05));
    ctx.strokeStyle = j > 0.5 ? shaded(kind.hair, 0.62, 0.5) : shaded(kind.hair, 1.25, 0.45);
    ctx.lineWidth = 0.45 + 0.35 * hash01(i, 2);
    ctx.stroke();
  }
  if (load > 0.02) {
    // Ink soaks up from the tip, further along some hairs than others.
    const reach = Math.min(1, 0.22 + 0.78 * load);
    const end = x0 + (reach + 0.22) * L;
    g = ctx.createLinearGradient(x0, cy, end, cy);
    g.addColorStop(0, ink(1));
    g.addColorStop(reach / (reach + 0.22), ink(0.94));
    g.addColorStop(1, ink(0));
    ctx.fillStyle = g;
    ctx.fillRect(x0 - 2, cy - R * 1.2, (reach + 0.22) * L + 2, R * 2.4);
    for (let i = 0; i < strands; i += 2) {
      const v = ((i + 0.5) / strands) * 2 - 1;
      const far = Math.min(1, reach + 0.05 + 0.2 * hash01(i, 3));
      ctx.beginPath();
      ctx.moveTo(...pt(0.02, v * 0.05));
      ctx.quadraticCurveTo(...pt(far * 0.55, v * 1.1 * far), ...pt(far, v * (0.84 + 0.2 * (1 - far))));
      ctx.strokeStyle = ink(0.55);
      ctx.lineWidth = 0.8;
      ctx.stroke();
    }
    // Wet hair shines.
    ctx.save();
    ctx.filter = 'blur(0.7px)';
    ctx.beginPath();
    ctx.moveTo(...pt(0.12, -0.2));
    ctx.quadraticCurveTo(...pt(0.4, -0.72), ...pt(Math.min(reach, 0.8), -0.62));
    ctx.strokeStyle = `rgb(255 255 255 / ${0.22 + 0.25 * load})`;
    ctx.lineWidth = Math.max(0.8, R * 0.12);
    ctx.lineCap = 'round';
    ctx.stroke();
    ctx.restore();
  } else {
    // A washed brush never quite loses the grey at its tip.
    g = ctx.createLinearGradient(...pt(0, 0), ...pt(0.32, 0));
    g.addColorStop(0, 'rgb(0 0 0 / 0.24)');
    g.addColorStop(1, 'rgb(0 0 0 / 0)');
    ctx.fillStyle = g;
    ctx.fill(tuft);
  }
  // Roundness.
  g = ctx.createLinearGradient(0, cy - R, 0, cy + R);
  g.addColorStop(0, 'rgb(255 255 255 / 0.2)');
  g.addColorStop(0.42, 'rgb(255 255 255 / 0)');
  g.addColorStop(1, 'rgb(0 0 0 / 0.34)');
  ctx.fillStyle = g;
  ctx.fill(tuft);
  ctx.restore();

  // Handle: lacquered bamboo.
  const hx = xh - 1, hy = cy - hr, hw = width - xh + 6, hh = hr * 2;
  g = ctx.createLinearGradient(0, hy, 0, hy + hh);
  g.addColorStop(0, shaded(kind.handle, 0.95));
  g.addColorStop(0.24, shaded(kind.handle, 1.3));
  g.addColorStop(0.52, shaded(kind.handle, 1));
  g.addColorStop(1, shaded(kind.handle, 0.5));
  ctx.fillStyle = g;
  ctx.fillRect(hx, hy, hw, hh);
  for (let i = 0; i < 6; i++) {
    const y = hy + (0.12 + 0.76 * hash01(i, 7)) * hh;
    ctx.beginPath();
    ctx.moveTo(hx, y);
    ctx.lineTo(hx + hw, y + (hash01(i, 8) - 0.5) * 0.8);
    ctx.strokeStyle = i % 2 === 0 ? 'rgb(0 0 0 / 0.1)' : 'rgb(255 255 255 / 0.1)';
    ctx.lineWidth = 0.5;
    ctx.stroke();
  }
  ctx.save();
  ctx.filter = 'blur(0.5px)';
  ctx.beginPath();
  ctx.moveTo(hx, cy - hr * 0.5);
  ctx.lineTo(hx + hw, cy - hr * 0.5);
  ctx.strokeStyle = 'rgb(255 255 255 / 0.3)';
  ctx.lineWidth = Math.max(0.8, hr * 0.16);
  ctx.stroke();
  ctx.restore();
  // A node of the bamboo.
  const nodeX = xh + 34 * scale;
  ctx.fillStyle = 'rgb(0 0 0 / 0.3)';
  ctx.fillRect(nodeX, hy, 1, hh);
  ctx.fillStyle = 'rgb(255 255 255 / 0.16)';
  ctx.fillRect(nodeX + 1, hy, 1.2, hh);
  // The maker's inscription, cut along the handle and filled with colour.
  const lightHandle = kind.handle.r + kind.handle.g + kind.handle.b > 1.2;
  ctx.fillStyle = lightHandle ? 'rgb(26 69 51 / 0.85)' : 'rgb(224 186 102 / 0.85)';
  ctx.font = `600 ${Math.max(6.5, hr * 1.15)}px "Songti SC", "Noto Serif SC", serif`;
  ctx.textAlign = 'center';
  ctx.textBaseline = 'middle';
  const glyphs = [...('翰墨' + kind.name)];
  const step = Math.max(8, hr * 1.5);
  glyphs.forEach((glyph, i) => {
    ctx.save();
    ctx.translate(xh + 46 * scale + (glyphs.length - 1 - i) * step, cy);
    ctx.rotate(Math.PI / 2);
    ctx.fillText(glyph, 0, 0);
    ctx.restore();
  });

  // Ferrule: dark horn, a cup on the big brush, bound with brass.
  const fr = cup ? R * 0.9 : hr * 1.08;
  const ferrule = new Path2D();
  if (cup) {
    ferrule.moveTo(x1 - 0.5, cy - fr);
    ferrule.bezierCurveTo(x1 + m.ferrule * 0.75, cy - fr, xh - m.ferrule * 0.3, cy - hr * 1.12, xh, cy - hr * 1.12);
    ferrule.lineTo(xh, cy + hr * 1.12);
    ferrule.bezierCurveTo(xh - m.ferrule * 0.3, cy + hr * 1.12, x1 + m.ferrule * 0.75, cy + fr, x1 - 0.5, cy + fr);
    ferrule.closePath();
  } else {
    ferrule.roundRect(x1 - 0.5, cy - fr, m.ferrule + 0.5, fr * 2, 1);
  }
  g = ctx.createLinearGradient(0, cy - fr, 0, cy + fr);
  g.addColorStop(0, 'rgb(51 38 31)');
  g.addColorStop(0.26, 'rgb(107 87 71)');
  g.addColorStop(0.6, 'rgb(33 23 18)');
  g.addColorStop(1, 'rgb(10 8 8)');
  ctx.fillStyle = g;
  ctx.fill(ferrule);
  for (const [x, half] of [
    [x1 - 0.3, fr],
    [xh - 1.6, cup ? hr * 1.14 : fr],
  ]) {
    g = ctx.createLinearGradient(0, cy - half, 0, cy + half);
    g.addColorStop(0, 'rgb(158 122 56)');
    g.addColorStop(0.33, 'rgb(250 224 148)');
    g.addColorStop(0.66, 'rgb(179 138 61)');
    g.addColorStop(1, 'rgb(77 56 26)');
    ctx.fillStyle = g;
    ctx.beginPath();
    ctx.roundRect(x, cy - half - 0.4, 1.9, half * 2 + 0.8, 0.8);
    ctx.fill();
  }
}
