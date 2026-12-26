// Port of DecorPainter in apps/ios/Hanmo/Models/Decor.swift: draws a sheet's 装饰 (底纹、字底、
// 边框、角花、天头地脚) on a clear ground, for the renderer to print between paper and ink. The site
// only shows it on the works that come with it; the pictures they use are in public/decor.
import { host } from '../host';
import { add, LCG_A, LCG_C, mul, or, shr, toNumber, u64, type U64 } from '../u64';
import { guideLayout, type Decor, type DecorTone, type GuideConfig } from '@hanmo/core';

type RGB = [number, number, number];
type Ctx = CanvasRenderingContext2D;
interface Rect { x: number; y: number; w: number; h: number }

interface Asset {
  id: string;
  /** The picture's file in public/decor; none for those drawn in code. */
  file?: string;
  /** 字底 that fill the whole cell and run into the next. */
  fill?: boolean;
  /** 天头地脚 that is one mark at the foot. */
  mark?: boolean;
  /** Accompanied by `<file>-accent.png` for the indigo layer. */
  duo?: boolean;
}

const ASSETS: Asset[] = [
  { id: 'sajin' }, { id: 'lengjin' }, { id: 'lingfang' }, { id: 'yuan' },
  { id: 'shuangxian' }, { id: 'huiwen' }, { id: 'lianzhu' }, { id: 'fangsheng' },
  { id: 'xiangyun', file: 'ground-xiangyun' }, { id: 'mudan', file: 'ground-mudan' },
  { id: 'tuanlong', file: 'cell-tuanlong' }, { id: 'longfeng', file: 'cell-longfeng' },
  { id: 'yuntuan', file: 'cell-yuntuan' }, { id: 'mudantuan', file: 'cell-mudantuan', duo: true },
  { id: 'baoxiang', file: 'cell-baoxiang' }, { id: 'jiexiang', file: 'cell-jiexiang' },
  { id: 'yanhua', file: 'cell-yanhua' }, { id: 'yunkaiguang', file: 'cell-yunkaiguang', fill: true },
  { id: 'yun-corner', file: 'corner-ruyi' }, { id: 'bat-corner', file: 'corner-bianfu' },
  { id: 'lanyun-corner', file: 'corner-lanyun', duo: true }, { id: 'mudan-corner', file: 'corner-mudan', duo: true },
  { id: 'ends-erlong', file: 'ends-erlong' }, { id: 'ends-ruyi', file: 'ends-ruyi' },
  { id: 'ends-mudan', file: 'ends-mudan' }, { id: 'ends-huiwen', file: 'ends-huiwen' },
  { id: 'tu2027', file: 'emblem-tu2027', mark: true },
];
const find = (id: string | null | undefined) => (id ? ASSETS.find((a) => a.id === id) ?? null : null);

const TONES: Record<DecorTone, RGB> = {
  // A soft champagne gold, as foil reads on red paper.
  gold: [0.86, 0.71, 0.45],
  ink: [0.09, 0.08, 0.07],
  vermilion: [0.76, 0.2, 0.13],
  white: [0.98, 0.96, 0.9],
};
/** The deep indigo some pictures have beside their lines, whatever the tone. */
const ACCENT: RGB = [0.16, 0.25, 0.5];
const css = ([r, g, b]: RGB, a = 1) => `rgba(${Math.round(r * 255)},${Math.round(g * 255)},${Math.round(b * 255)},${a})`;

// MARK: Pictures

const masks = new Map<string, Promise<ImageBitmap | null>>();
function mask(file: string): Promise<ImageBitmap | null> {
  let kept = masks.get(file);
  if (!kept) {
    kept = host.asset
      .bitmap(`decor/${file}.png`)
      .then((bm) => {
        if (!bm) masks.delete(file);
        return bm;
      })
      .catch(() => {
        masks.delete(file);
        return null;
      });
    masks.set(file, kept);
  }
  return kept;
}

function canvas(w: number, h: number) {
  const c = document.createElement('canvas');
  c.width = Math.max(1, w);
  c.height = Math.max(1, h);
  return c;
}

/** A picture's mask filled with the colour, the accent's blue under its lines. */
async function tinted(asset: Asset, color: RGB): Promise<HTMLCanvasElement | null> {
  const file = asset.file!;
  const [m, accent] = await Promise.all([mask(file), asset.duo ? mask(`${file}-accent`) : Promise.resolve(null)]);
  if (!m) return null;
  const c = canvas(m.width, m.height);
  const ctx = c.getContext('2d')!;
  ctx.fillStyle = css(color);
  ctx.fillRect(0, 0, c.width, c.height);
  ctx.globalCompositeOperation = 'destination-in';
  ctx.drawImage(m, 0, 0);
  if (accent) {
    const layer = canvas(m.width, m.height);
    const l = layer.getContext('2d')!;
    l.fillStyle = css(ACCENT);
    l.fillRect(0, 0, layer.width, layer.height);
    l.globalCompositeOperation = 'destination-in';
    l.drawImage(accent, 0, 0, layer.width, layer.height);
    ctx.globalCompositeOperation = 'destination-over';
    ctx.drawImage(layer, 0, 0);
  }
  return c;
}

// MARK: Cells

/** Where the guide's cells lie, as fractions of the sheet (as GuideConfig.layout on iOS). */
function cells(guide: GuideConfig, widthCM: number, heightCM: number): Rect[] {
  const l = guideLayout(guide, widthCM, heightCM);
  if (!l) return [];
  const out: Rect[] = [];
  for (let r = 0; r < l.rows; r++)
    for (let c = 0; c < l.cols; c++) out.push({ x: l.x + c * (l.cellW + l.gapW), y: l.y + r * (l.cellH + l.gapH), w: l.cellW, h: l.cellH });
  return out;
}

// MARK: Drawing it

/**
 * The decoration of a sheet `widthCM` × `heightCM` with `guide`'s cells, `longSide` pixels
 * along its longer side, premultiplied; null if there is nothing to draw.
 */
export async function decorPicture(decor: Decor | null | undefined, widthCM: number, heightCM: number, guide: GuideConfig, longSide: number): Promise<ImageBitmap | null> {
  if (!decor || widthCM <= 0 || heightCM <= 0 || !(longSide > 0)) return null;
  const slots = [decor.ground, decor.cell, decor.edge, decor.corner, decor.ends].map(find);
  if (slots.every((a) => !a)) return null;
  const [ground, cell, edgeA, cornerA, endsA] = slots;
  const color = TONES[decor.tone ?? 'gold'] ?? TONES.gold;
  // The pictures first, so the drawing itself is all at once.
  const pics = new Map<string, HTMLCanvasElement | null>();
  await Promise.all(slots.filter((a): a is Asset => !!a?.file).map(async (a) => pics.set(a.file!, await tinted(a, color))));
  const pic = (a: Asset | null) => (a?.file ? pics.get(a.file) ?? null : null);

  const k = longSide / Math.max(widthCM, heightCM);
  const W = Math.max(1, Math.round(widthCM * k)), H = Math.max(1, Math.round(heightCM * k));
  const leafSeed = Math.max(0, Math.round(widthCM * 100)) * 7 + Math.max(0, Math.round(heightCM * 100)) * 13;
  const c = canvas(W, H);
  const ctx = c.getContext('2d')!;
  ctx.imageSmoothingQuality = 'high';
  ctx.lineCap = 'square';
  ctx.lineJoin = 'miter';
  const paper: Rect = { x: 0, y: 0, w: W, h: H };
  const short = Math.min(W, H);

  if (ground) {
    ctx.save();
    ctx.beginPath();
    ctx.rect(0, 0, W, H);
    ctx.clip();
    // Gold leaf is laid on full; a pattern only faintly, a picture a little more.
    ctx.globalAlpha = ground.id === 'sajin' || ground.id === 'lengjin' ? 0.9 : ground.file ? 0.38 : 0.2;
    drawGround(ctx, ground, pic(ground), paper, short * 0.16, color, leafSeed);
    ctx.restore();
  }
  if (cell) {
    for (const f of cells(guide, widthCM, heightCM)) drawCell(ctx, cell, pic(cell), { x: f.x * W, y: f.y * H, w: f.w * W, h: f.h * H }, color);
  }
  const inset = short * 0.035;
  const band = short * 0.06;
  const frame = insetRect(paper, inset);
  const cornerSide = edgeA ? band * 2.6 : short * 0.2;
  if (edgeA) {
    ctx.save();
    if (cornerA) {
      // Everything but the four corner squares.
      ctx.beginPath();
      ctx.rect(-1, -1, W + 2, H + 2);
      for (const [x, y] of [[frame.x, frame.y], [frame.x + frame.w - cornerSide, frame.y], [frame.x, frame.y + frame.h - cornerSide], [frame.x + frame.w - cornerSide, frame.y + frame.h - cornerSide]])
        ctx.rect(x - 1, y - 1, cornerSide + 2, cornerSide + 2);
      ctx.clip('evenodd');
    }
    drawEdge(ctx, edgeA.id, frame, band, cornerA ? cornerSide : 0, color);
    ctx.restore();
  }
  const endsPic = pic(endsA);
  if (endsA && !endsA.mark && endsPic) drawEnds(ctx, endsPic, edgeA ? insetRect(frame, band * 1.15) : frame);
  const cornerPic = pic(cornerA);
  if (cornerA && cornerPic) drawCorners(ctx, cornerPic, frame, cornerSide);
  if (endsA?.mark && endsPic) {
    // Kept clear of the border and of the corner pieces.
    const edgeClear = edgeA ? inset + band * 1.15 : 0;
    const cornerReach = cornerA ? inset + cornerSide : 0;
    drawEmblem(ctx, endsPic, paper, edgeClear, cornerReach);
  }
  return createImageBitmap(c, { premultiplyAlpha: 'premultiply' });
}

const insetRect = (r: Rect, d: number): Rect => ({ x: r.x + d, y: r.y + d, w: r.w - 2 * d, h: r.h - 2 * d });

/** The year's mark, upright at the foot of the sheet. */
function drawEmblem(ctx: Ctx, image: HTMLCanvasElement, sheet: Rect, edgeClear: number, cornerReach: number) {
  const aspect = image.width / Math.max(1, image.height);
  const area = insetRect(sheet, edgeClear);
  const short = Math.min(area.w, area.h);
  const midX = area.x + area.w / 2, maxY = area.y + area.h;
  let box: Rect;
  if (area.h > area.w * 2) {
    // A tall line: across the foot, above the corner pieces.
    box = { x: area.x + short * 0.1, y: maxY - short * 0.3, w: short * 0.8, h: short * 0.26 };
    box.y = Math.min(box.y, sheet.y + sheet.h - cornerReach - box.h);
  } else if (area.w > area.h * 2) {
    box = { x: midX - short * 0.3, y: maxY - short * 0.2, w: short * 0.6, h: short * 0.16 };
  } else {
    box = { x: midX - short * 0.16, y: maxY - short * 0.17, w: short * 0.32, h: short * 0.14 };
  }
  const w = Math.min(box.w, box.h * aspect), h = w / aspect;
  ctx.drawImage(image, box.x + box.w / 2 - w / 2, box.y + box.h / 2 - h / 2, w, h);
}

// MARK: 底纹

function drawGround(ctx: Ctx, asset: Asset, image: HTMLCanvasElement | null, rect: Rect, t: number, color: RGB, leafSeed: number) {
  if (asset.file) {
    if (!image) return;
    // A seamless tile, repeated.
    const step = Math.max(1, t * 2);
    for (let y = rect.y; y < rect.y + rect.h; y += step)
      for (let x = rect.x; x < rect.x + rect.w; x += step) ctx.drawImage(image, x, y, step, step);
    return;
  }
  ctx.fillStyle = css(color);
  leaf(ctx, asset.id === 'lengjin', rect, leafSeed);
}

/** The same numbers for the same seed, as on iOS (a 64-bit LCG). */
class Seeded {
  private seed: U64;
  constructor(seed: number) {
    this.seed = or(u64(Math.max(0, Math.trunc(seed))), u64(1));
  }
  unit() {
    this.seed = add(mul(this.seed, LCG_A), LCG_C);
    return toNumber(shr(this.seed, 11)) / 2 ** 53;
  }
}

/** 洒金: flakes of gold leaf scattered at random; `fine` is 细金, many small specks. */
function leaf(ctx: Ctx, fine: boolean, rect: Rect, seed: number) {
  const short = Math.min(rect.w, rect.h);
  if (!(short > 0) || !(rect.w > 0) || !(rect.h > 0)) return;
  const rng = new Seeded(seed);
  const biggest = short * (fine ? 0.006 : 0.016);
  const spacing = Math.max(0.5, short * (fine ? 0.035 : 0.075));
  const count = Math.min(200_000, Math.floor((rect.w * rect.h) / (spacing * spacing)));
  ctx.beginPath();
  for (let n = 0; n < count; n++) {
    const cx = rect.x + rng.unit() * rect.w, cy = rect.y + rng.unit() * rect.h;
    const u = rng.unit();
    const r = biggest * (0.25 + 0.75 * u * u * u);
    const corners = 4 + Math.floor(rng.unit() * 4);
    const turn = rng.unit() * Math.PI * 2;
    for (let i = 0; i < corners; i++) {
      const a = turn + (i / corners) * Math.PI * 2 + (rng.unit() - 0.5) * 0.6;
      const rr = r * (0.45 + 0.55 * rng.unit());
      const x = cx + Math.cos(a) * rr, y = cy + Math.sin(a) * rr;
      if (i === 0) ctx.moveTo(x, y);
      else ctx.lineTo(x, y);
    }
    ctx.closePath();
    if ((n + 1) % 1024 === 0) {
      ctx.fill();
      ctx.beginPath();
    }
  }
  ctx.fill();
}

// MARK: 天头地脚

function drawEnds(ctx: Ctx, image: HTMLCanvasElement, rect: Rect) {
  const tall = rect.h >= rect.w;
  const across = tall ? rect.w : rect.h;
  const along = tall ? rect.h : rect.w;
  const aspect = image.width / Math.max(1, image.height);
  const h = Math.min(across / aspect, across * 0.28, along * 0.2);
  const w = h * aspect;
  const placings: ((c: Ctx) => void)[] = tall
    ? [(c) => c.translate(rect.x, rect.y), (c) => { c.translate(rect.x, rect.y + rect.h); c.scale(1, -1); }]
    : [(c) => { c.translate(rect.x, rect.y + rect.h); c.rotate(-Math.PI / 2); }, (c) => { c.translate(rect.x + rect.w, rect.y); c.rotate(Math.PI / 2); }];
  for (const place of placings) {
    ctx.save();
    place(ctx);
    ctx.drawImage(image, (across - w) / 2, 0, w, h);
    ctx.restore();
  }
}

// MARK: 字底

function drawCell(ctx: Ctx, asset: Asset, image: HTMLCanvasElement | null, r: Rect, color: RGB) {
  if (asset.file) {
    if (!image) return;
    if (asset.fill) {
      ctx.drawImage(image, r.x - r.w * 0.06, r.y - r.h * 0.06, r.w * 1.12, r.h * 1.12);
    } else {
      // About three quarters of the cell, fitted, a shade lighter.
      const s = Math.min(r.w, r.h) * 0.78;
      const aspect = image.width / Math.max(1, image.height);
      const w = aspect >= 1 ? s : s * aspect, h = aspect >= 1 ? s / aspect : s;
      ctx.save();
      ctx.globalAlpha = 0.85;
      ctx.drawImage(image, r.x + r.w / 2 - w / 2, r.y + r.h / 2 - h / 2, w, h);
      ctx.restore();
    }
    return;
  }
  const s = Math.min(r.w, r.h);
  const cx = r.x + r.w / 2, cy = r.y + r.h / 2;
  const lw = s * 0.014;
  ctx.save();
  ctx.strokeStyle = css(color);
  ctx.fillStyle = css(color, 0.16);
  ctx.lineWidth = lw;
  if (asset.id === 'lingfang') {
    const h = s * 0.47;
    diamond(ctx, cx, cy, h);
    ctx.fill();
    ctx.stroke();
    ctx.lineWidth = lw * 0.6;
    diamond(ctx, cx, cy, h * 0.9);
    ctx.stroke();
  } else {
    const rr = s * 0.4;
    ctx.beginPath();
    ctx.arc(cx, cy, rr, 0, Math.PI * 2);
    ctx.fill();
    ctx.stroke();
    ctx.lineWidth = lw * 0.6;
    ctx.beginPath();
    ctx.arc(cx, cy, rr * 0.9, 0, Math.PI * 2);
    ctx.stroke();
  }
  ctx.restore();
}

function diamond(ctx: Ctx, cx: number, cy: number, h: number, begin = true) {
  if (begin) ctx.beginPath();
  ctx.moveTo(cx, cy - h);
  ctx.lineTo(cx + h, cy);
  ctx.lineTo(cx, cy + h);
  ctx.lineTo(cx - h, cy);
  ctx.closePath();
}

// MARK: 边框

/** A border drawn in code: two rules and a running pattern laid out afresh along each side;
 *  `keepClear` from each corner is left to the corner pieces. */
function drawEdge(ctx: Ctx, id: string, rect: Rect, b: number, keepClear: number, color: RGB) {
  ctx.save();
  ctx.strokeStyle = css(color);
  ctx.fillStyle = css(color);
  ctx.lineCap = 'butt';
  ctx.lineJoin = 'miter';
  const outer = b * 0.075, inner = b * 0.045;
  const strokeInset = (d: number) => ctx.strokeRect(rect.x + d, rect.y + d, rect.w - 2 * d, rect.h - 2 * d);
  if (id === 'shuangxian') {
    ctx.lineWidth = outer * 1.3;
    strokeInset(outer * 0.65);
    ctx.lineWidth = inner;
    strokeInset(b * 0.42);
    ctx.restore();
    return;
  }
  ctx.lineWidth = outer;
  strokeInset(outer / 2);
  ctx.lineWidth = inner;
  strokeInset(b - inner / 2);
  const clear = Math.max(keepClear, b);
  const maxX = rect.x + rect.w, maxY = rect.y + rect.h;
  for (let side = 0; side < 4; side++) {
    const long = side % 2 === 0 ? rect.w : rect.h;
    const span = long - 2 * clear;
    if (span <= b) continue;
    ctx.save();
    if (side === 0) ctx.translate(rect.x + clear, rect.y);
    else if (side === 1) { ctx.translate(maxX, rect.y + clear); ctx.rotate(Math.PI / 2); }
    else if (side === 2) { ctx.translate(maxX - clear, maxY); ctx.rotate(Math.PI); }
    else { ctx.translate(rect.x, maxY - clear); ctx.rotate(-Math.PI / 2); }
    run(ctx, id, span, b);
    ctx.restore();
  }
  if (keepClear <= 0) {
    // The corner squares: closed off from the run, with a motif of their own.
    [[rect.x, rect.y], [maxX, rect.y], [rect.x, maxY], [maxX, maxY]].forEach(([x, y], i) => {
      ctx.save();
      ctx.translate(x, y);
      ctx.scale(i % 2 === 0 ? 1 : -1, i < 2 ? 1 : -1);
      ctx.lineWidth = inner;
      ctx.beginPath();
      ctx.moveTo(b - inner / 2, 0);
      ctx.lineTo(b - inner / 2, b);
      ctx.moveTo(0, b - inner / 2);
      ctx.lineTo(b, b - inner / 2);
      ctx.stroke();
      cornerMotif(ctx, id, b);
      ctx.restore();
    });
  }
  ctx.restore();
}

/** One side's run of pattern, x 0…L, y 0…b inward. */
function run(ctx: Ctx, id: string, L: number, b: number) {
  const top = b * 0.24, h = b * 0.52;
  if (id === 'lianzhu') {
    const r = b * 0.15;
    const n = Math.max(1, Math.round(L / (r * 3.4)));
    const step = L / n;
    ctx.beginPath();
    for (let i = 0; i < n; i++) {
      const x = (i + 0.5) * step;
      ctx.moveTo(x + r, b / 2);
      ctx.arc(x, b / 2, r, 0, Math.PI * 2);
    }
    ctx.fill();
  } else if (id === 'fangsheng') {
    const n = Math.max(1, Math.round(L / (h * 1.5)));
    const w = L / n;
    ctx.lineWidth = b * 0.055;
    ctx.beginPath();
    for (let i = 0; i < n; i++) {
      const x0 = i * w, mid = top + h / 2;
      ctx.moveTo(x0, mid);
      ctx.lineTo(x0 + w / 2, top);
      ctx.lineTo(x0 + w, mid);
      ctx.lineTo(x0 + w / 2, top + h);
      ctx.closePath();
      const r = h * 0.11;
      ctx.moveTo(x0 + w / 2 + r, mid);
      ctx.arc(x0 + w / 2, mid, r, 0, Math.PI * 2);
    }
    ctx.stroke();
  } else {
    // 回纹: the running key fret on a grid 4 cells high; a hook is 4 wide with a cell between.
    const g = h / 4;
    const n = Math.max(1, Math.round((L + g) / (5 * g)));
    const gx = L / (5 * n - 1);
    ctx.lineWidth = g * 0.42;
    const p = (cx: number, cy: number): [number, number] => [cx * gx, top + h - cy * g];
    ctx.beginPath();
    ctx.moveTo(...p(0, 0));
    ctx.lineTo(...p(5 * n - 1, 0));
    const hook = [[0, 0], [0, 4], [4, 4], [4, 1], [1, 1], [1, 3], [3, 3], [3, 2], [2, 2]];
    for (let i = 0; i < n; i++) {
      const ox = 5 * i;
      ctx.moveTo(...p(ox + hook[0][0], hook[0][1]));
      for (const [qx, qy] of hook.slice(1)) ctx.lineTo(...p(ox + qx, qy));
    }
    ctx.stroke();
  }
}

/** What sits in a border's corner square, `s` on a side. */
function cornerMotif(ctx: Ctx, id: string, s: number) {
  const c = s / 2;
  if (id === 'lianzhu') {
    ctx.beginPath();
    ctx.arc(c, c, s * 0.2, 0, Math.PI * 2);
    ctx.fill();
  } else if (id === 'fangsheng') {
    ctx.lineWidth = s * 0.055;
    diamond(ctx, c, c, s * 0.3);
    const r = s * 0.06;
    ctx.moveTo(c + r, c);
    ctx.arc(c, c, r, 0, Math.PI * 2);
    ctx.stroke();
  } else {
    // A 回: a square spiral on the same grid as the run.
    const g = (s * 0.52) / 4, o = c - 2 * g;
    ctx.lineWidth = g * 0.42;
    const pts = [[0, 4], [0, 0], [4, 0], [4, 4], [1, 4], [1, 1], [3, 1], [3, 3], [2, 3], [2, 2]];
    ctx.beginPath();
    ctx.moveTo(o + pts[0][0] * g, o + pts[0][1] * g);
    for (const [x, y] of pts.slice(1)) ctx.lineTo(o + x * g, o + y * g);
    ctx.stroke();
  }
}

// MARK: 角花

/** Drawn once for the top left corner, mirrored for the others. */
function drawCorners(ctx: Ctx, image: HTMLCanvasElement, rect: Rect, s: number) {
  const maxX = rect.x + rect.w, maxY = rect.y + rect.h;
  [[rect.x, rect.y], [maxX, rect.y], [rect.x, maxY], [maxX, maxY]].forEach(([x, y], i) => {
    ctx.save();
    ctx.translate(x, y);
    ctx.scale(i % 2 === 0 ? 1 : -1, i < 2 ? 1 : -1);
    ctx.drawImage(image, 0, 0, s, s);
    ctx.restore();
  });
}
