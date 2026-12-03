// Port of RubberBlock in apps/ios/Hanmo/Desk/DeskObjects.swift: a block rubber lying among the
// brushes, its rubbing end to the left; the paper sleeve runs off the right edge.

/** Drawn size of the bare end and the block's thickness, in CSS px. */
export function rubberMetrics(scale = 1) {
  return { bare: 24 * scale, thickness: 21 * scale };
}

export function drawRubber(ctx: CanvasRenderingContext2D, width: number, height: number, opts: { scale?: number } = {}) {
  const scale = opts.scale ?? 1;
  const m = rubberMetrics(scale);
  const R = m.thickness / 2;
  const cy = height / 2;
  const x0 = 1.5, xs = x0 + m.bare;
  ctx.clearRect(0, 0, width, height);

  // The block: its working end rubbed round, more at the corner that meets the paper.
  const block = new Path2D();
  block.moveTo(width + 6, cy - R);
  block.lineTo(x0 + R * 0.8, cy - R);
  block.bezierCurveTo(x0 + R * 0.25, cy - R, x0, cy - R * 0.7, x0, cy - R * 0.2);
  block.lineTo(x0 + R * 0.06, cy + R * 0.5);
  block.bezierCurveTo(x0 + R * 0.1, cy + R * 0.86, x0 + R * 0.3, cy + R, x0 + R * 0.62, cy + R);
  block.lineTo(width + 6, cy + R);
  block.closePath();

  ctx.save();
  ctx.clip(block);
  let g = ctx.createLinearGradient(0, cy - R, 0, cy + R);
  g.addColorStop(0, 'rgb(240 237 228)');
  g.addColorStop(0.22, 'rgb(252 250 244)');
  g.addColorStop(0.6, 'rgb(236 232 221)');
  g.addColorStop(1, 'rgb(182 176 162)');
  ctx.fillStyle = g;
  ctx.fill(block);
  // What it has taken off the paper stays on the end, in smears along the way it was rubbed.
  g = ctx.createLinearGradient(x0, cy, x0 + m.bare * 0.62, cy);
  g.addColorStop(0, 'rgb(40 38 36 / 0.5)');
  g.addColorStop(0.35, 'rgb(40 38 36 / 0.2)');
  g.addColorStop(1, 'rgb(40 38 36 / 0)');
  ctx.fillStyle = g;
  ctx.fill(block);
  ctx.lineCap = 'round';
  for (let i = 0; i < 5; i++) {
    const v = [-0.62, -0.3, 0.02, 0.36, 0.68][i];
    const len = [0.3, 0.46, 0.36, 0.5, 0.28][i];
    ctx.beginPath();
    ctx.moveTo(x0 + 1.5, cy + v * R);
    ctx.lineTo(x0 + m.bare * len, cy + (v + 0.1) * R);
    ctx.strokeStyle = `rgb(30 28 27 / ${i % 2 === 0 ? 0.16 : 0.1})`;
    ctx.lineWidth = Math.max(0.8, R * 0.12);
    ctx.stroke();
  }
  // Rounded over at the end.
  g = ctx.createLinearGradient(x0, cy, x0 + R * 0.7, cy);
  g.addColorStop(0, 'rgb(0 0 0 / 0.2)');
  g.addColorStop(1, 'rgb(0 0 0 / 0)');
  ctx.fillStyle = g;
  ctx.fill(block);
  // The sleeve's shadow on the rubber.
  g = ctx.createLinearGradient(xs - 5 * scale, cy, xs, cy);
  g.addColorStop(0, 'rgb(0 0 0 / 0)');
  g.addColorStop(1, 'rgb(0 0 0 / 0.26)');
  ctx.fillStyle = g;
  ctx.fillRect(xs - 5 * scale, cy - R, 5 * scale, R * 2);
  ctx.save();
  ctx.filter = 'blur(0.6px)';
  ctx.beginPath();
  ctx.moveTo(x0 + R * 0.7, cy - R * 0.62);
  ctx.lineTo(xs - 2, cy - R * 0.62);
  ctx.strokeStyle = 'rgb(255 255 255 / 0.7)';
  ctx.lineWidth = Math.max(0.8, R * 0.14);
  ctx.stroke();
  ctx.restore();
  ctx.restore();

  // The sleeve: indigo paper wrapped a hair proud of the block.
  const sr = R + 0.7;
  const sx = xs, sw = width - xs + 6;
  g = ctx.createLinearGradient(0, cy - sr, 0, cy + sr);
  g.addColorStop(0, 'rgb(40 60 104)');
  g.addColorStop(0.2, 'rgb(58 84 138)');
  g.addColorStop(0.55, 'rgb(38 58 102)');
  g.addColorStop(1, 'rgb(17 27 54)');
  ctx.fillStyle = g;
  ctx.beginPath();
  ctx.roundRect(sx, cy - sr, sw, sr * 2, 1);
  ctx.fill();
  // The cut edge of the paper catches the light.
  ctx.fillStyle = 'rgb(255 255 255 / 0.3)';
  ctx.fillRect(sx, cy - sr + 0.6, 0.8, sr * 2 - 1.2);
  // Two gold rules, and the maker's name between them and the edge of the screen.
  const gold = (x: number, w: number) => {
    const gg = ctx.createLinearGradient(0, cy - sr, 0, cy + sr);
    gg.addColorStop(0, 'rgb(158 122 56)');
    gg.addColorStop(0.3, 'rgb(246 220 146)');
    gg.addColorStop(0.66, 'rgb(190 148 70)');
    gg.addColorStop(1, 'rgb(84 62 30)');
    ctx.fillStyle = gg;
    ctx.fillRect(x, cy - sr, w, sr * 2);
  };
  gold(sx + 4 * scale, 1.6);
  gold(sx + 4 * scale + 3.4, 0.8);
  ctx.fillStyle = 'rgb(232 198 118 / 0.9)';
  const size = Math.max(7, R * 0.92);
  ctx.font = `600 ${size}px "Songti SC", "Noto Serif SC", serif`;
  ctx.textAlign = 'center';
  ctx.textBaseline = 'middle';
  const glyphs = [...'翰墨'];
  const step = size * 1.25;
  glyphs.forEach((glyph, i) => {
    ctx.save();
    ctx.translate(sx + 15 * scale + (glyphs.length - 1 - i) * step, cy);
    ctx.rotate(Math.PI / 2);
    ctx.fillText(glyph, 0, 0);
    ctx.restore();
  });
}
