// The one canvas everything is drawn on. Each frame the screens hand over a list of drawing
// operations; the compositor compares it with the last one, works out which parts of the screen
// changed, and draws the list again inside those parts only. Glass is drawn from what lies under
// it, so a change under a glass redraws the whole glass, while a change over one does not.
import type { DeskMaterial } from '@hanmo/core';
import {
  createContext,
  DeskPainter,
  GlassRenderer,
  Painter,
  type GL,
  type GlassStyle,
  type IRect,
  type RectStyle,
  type SpriteStyle,
} from '@hanmo/render';
import { SpriteCache, type Sprite } from './sprites';

export interface Rect {
  x: number;
  y: number;
  w: number;
  h: number;
}

/** Content drawn by its owner, which reports where it changed. */
export interface Drawable {
  draw(scissor: IRect, viewW: number, viewH: number, dpr: number): void;
}

interface OpBase {
  key: string;
  clip?: Rect | null;
}

export type Op = OpBase &
  (
    | { kind: 'desk'; rect: Rect; material: DeskMaterial; layout: { w: number; h: number }; name: string; radius?: number; opacity?: number; blur?: number }
    | { kind: 'rect'; rect: Rect; radius: number; style: RectStyle }
    | { kind: 'sprite'; rect: Rect; sprite: Sprite; style: SpriteStyle }
    | { kind: 'texture'; rect: Rect; tex: WebGLTexture; texID: number; style: SpriteStyle }
    | {
        kind: 'glass';
        rect: Rect;
        radius: number;
        style: GlassStyle;
        night: boolean;
        tint?: [number, number, number, number];
        press?: { amount: number; x: number; y: number };
        strength?: number;
        blur?: number;
        frost?: number;
        solid?: number;
        knobShadow?: boolean;
        /** Regular glass: flows into the other glass so marked that comes near it. */
        fuse?: boolean;
        /** Set here: the glass it has flowed into, drawn with it as one. */
        with?: GlassMember[];
      }
    | { kind: 'custom'; rect: Rect; bounds: Rect; drawable: Drawable; sig: string }
  );

type GlassOp = Extract<Op, { kind: 'glass' }>;
type GlassMember = Pick<GlassOp, 'rect' | 'radius' | 'tint' | 'press'>;

/**
 * How close (CSS px) glass marked to fuse comes to its neighbour before the two begin to flow into
 * one another; the narrower the gap, the wider the bridge. Gaps of this much or more are untouched,
 * so a row of buttons a little further apart keeps them apart until one swells or is pulled over.
 */
const FUSE = 8;

interface Placed {
  op: Op;
  sig: string;
  bounds: IRect | null;
  clip: IRect | null;
  /** A glass: the glass (its index in the frame) with which its copy of the page is taken. */
  group?: number;
  /** A glass: nothing under it changed this frame, so the copy of the page it has still holds. */
  kept?: boolean;
}

/** How far past the first glass of a group the others may lie, in operations. */
const GROUP_SPAN = 64;
/** As MAX_GLASS_PARTS: the most glass drawn as one. */
const MAX_FUSED = 8;
/** The most separate rectangles a frame is redrawn in. */
const MAX_RECTS = 8;
const EMPTY: IRect = { x0: 0, y0: 0, x1: 0, y1: 0 };
const area = (r: IRect) => Math.max(0, r.x1 - r.x0) * Math.max(0, r.y1 - r.y0);
export const intersect = (a: IRect, b: IRect): IRect | null => {
  const r = { x0: Math.max(a.x0, b.x0), y0: Math.max(a.y0, b.y0), x1: Math.min(a.x1, b.x1), y1: Math.min(a.y1, b.y1) };
  return r.x1 > r.x0 && r.y1 > r.y0 ? r : null;
};
const union = (a: IRect, b: IRect): IRect => ({ x0: Math.min(a.x0, b.x0), y0: Math.min(a.y0, b.y0), x1: Math.max(a.x1, b.x1), y1: Math.max(a.y1, b.y1) });
const overlaps = (a: IRect, b: IRect, slack = 0) => a.x0 - slack < b.x1 && b.x0 - slack < a.x1 && a.y0 - slack < b.y1 && b.y0 - slack < a.y1;

const n2 = (v: number) => Math.round(v * 100) / 100;
const rs = (r: Rect) => `${n2(r.x)},${n2(r.y)},${n2(r.w)},${n2(r.h)}`;
const arr = (a?: ArrayLike<number> | null) => (a ? Array.from(a, n2).join(',') : '-');

export class Compositor {
  readonly gl: GL;
  readonly painter: Painter;
  readonly glass: GlassRenderer;
  readonly desk: DeskPainter;
  readonly sprites: SpriteCache;
  dpr = 1;
  viewW = 1;
  viewH = 1;
  private placed: Placed[] = [];
  private byKey = new Map<string, Placed>();
  private reported: { key: string; rect: IRect }[] = [];
  private full = true;
  private texIDs = new WeakMap<WebGLTexture, number>();
  private nextTex = 1;
  private snapshots: { tex: WebGLTexture; w: number; h: number }[] = [];
  /** For a glance at the cost of the last frame. */
  stats = { rects: 0, area: 0, ops: 0, drawn: 0 };

  constructor(readonly canvas: HTMLCanvasElement) {
    // Alpha so the glass can copy the framebuffer into RGBA textures; everything drawn is opaque.
    this.gl = createContext(canvas, { preserveDrawingBuffer: true, premultipliedAlpha: true, alpha: true });
    this.painter = new Painter(this.gl);
    this.glass = new GlassRenderer(this.gl);
    this.desk = new DeskPainter(this.gl);
    this.sprites = new SpriteCache(this.gl);
  }

  /** Sizes the canvas to the window; true when it changed. */
  resize(cssW: number, cssH: number, dpr: number) {
    const w = Math.max(1, Math.round(cssW * dpr)), h = Math.max(1, Math.round(cssH * dpr));
    if (w === this.viewW && h === this.viewH && dpr === this.dpr) return false;
    if (dpr !== this.dpr) this.sprites.clear();
    this.dpr = dpr;
    this.viewW = w;
    this.viewH = h;
    this.canvas.width = w;
    this.canvas.height = h;
    this.sprites.dpr = dpr;
    this.glass.density = dpr;
    this.painter.viewW = w;
    this.painter.viewH = h;
    this.full = true;
    return true;
  }

  textureID(tex: WebGLTexture) {
    let id = this.texIDs.get(tex);
    if (!id) {
      id = this.nextTex++;
      this.texIDs.set(tex, id);
    }
    return id;
  }

  /** A new picture behind the same texture: whatever draws it must count as changed. */
  retexture(tex: WebGLTexture) {
    const id = this.nextTex++;
    this.texIDs.set(tex, id);
    return id;
  }

  /** Content under op `key` changed inside `rect` (CSS px). */
  report(key: string, rect: Rect) {
    const d = this.dev(rect);
    if (d) this.reported.push({ key, rect: d });
  }

  /** Same, in device pixels. */
  reportDevice(key: string, rect: IRect) {
    this.reported.push({ key, rect });
  }

  redrawAll() {
    this.full = true;
  }

  /** Where the glass of the last frame lies, shadows and all (device px). Whatever changes under
   *  one has all of it drawn again, so what moves every frame does well to keep clear of them. */
  glassRegions(): IRect[] {
    const out: IRect[] = [];
    for (const p of this.placed) if (p.op.kind === 'glass' && p.bounds) out.push(p.bounds);
    return out;
  }

  private dev(r: Rect): IRect | null {
    const s = this.dpr;
    const x0 = Math.floor(r.x * s), y0 = Math.floor(r.y * s), x1 = Math.ceil((r.x + r.w) * s), y1 = Math.ceil((r.y + r.h) * s);
    return x1 > x0 && y1 > y0 ? { x0, y0, x1, y1 } : null;
  }

  private sigOf(op: Op): string {
    const c = op.clip ? rs(op.clip) : '';
    switch (op.kind) {
      case 'desk':
        return `d|${rs(op.rect)}|${op.material.id}|${op.material.dark.r}|${op.material.light.g}|${op.layout.w}x${op.layout.h}|${n2(op.opacity ?? 1)}|${n2(op.blur ?? 0)}|${c}`;
      case 'rect': {
        const s = op.style;
        return `r|${rs(op.rect)}|${n2(op.radius)}|${arr(s.fill)}|${arr(s.fill2)}|${arr(s.stroke)}|${s.strokeWidth ?? ''}|${
          s.shadow ? `${s.shadow.dx},${s.shadow.dy},${s.shadow.blur},${arr(s.shadow.color)}` : ''
        }|${n2(s.opacity ?? 1)}|${n2(s.rotate ?? 0)}|${n2(s.blur ?? 0)}|${c}`;
      }
      case 'sprite':
        return `s|${op.sprite.id}|${rs(op.rect)}|${arr(op.style.tint)}|${n2(op.style.opacity ?? 1)}|${n2(op.style.rotate ?? 0)}|${arr(op.style.uv)}|${op.style.radius ?? 0}|${n2(op.style.blur ?? 0)}|${c}`;
      case 'texture':
        return `x|${op.texID}|${rs(op.rect)}|${n2(op.style.opacity ?? 1)}|${arr(op.style.uv)}|${op.style.radius ?? 0}|${n2(op.style.rotate ?? 0)}|${c}`;
      case 'glass':
        return `g|${rs(op.rect)}|${n2(op.radius)}|${op.style}|${op.night}|${arr(op.tint)}|${
          op.press ? `${n2(op.press.amount)},${n2(op.press.x)},${n2(op.press.y)}` : ''
        }|${n2(op.strength ?? 1)}|${op.blur ?? 0}|${n2(op.frost ?? 0)}|${n2(op.solid ?? 0)}|${op.knobShadow ? 1 : 0}|${c}|${(op.with ?? [])
          .map((w) => `${rs(w.rect)},${n2(w.radius)},${arr(w.tint)},${w.press ? `${n2(w.press.amount)},${n2(w.press.x)},${n2(w.press.y)}` : ''}`)
          .join(';')}`;
      case 'custom':
        return `c|${rs(op.rect)}|${op.sig}|${c}`;
    }
  }

  private glassSpec(op: Extract<Op, { kind: 'glass' }>) {
    const s = this.dpr;
    return {
      key: op.key,
      x: op.rect.x * s,
      y: op.rect.y * s,
      w: op.rect.w * s,
      h: op.rect.h * s,
      radius: op.radius * s,
      style: op.style,
      night: op.night,
      tint: op.tint,
      blur: op.blur,
      press: op.press ? { amount: op.press.amount, x: op.press.x * s, y: op.press.y * s } : undefined,
      strength: op.strength,
      frost: op.frost,
      solid: op.solid,
      knobShadow: op.knobShadow,
      with: op.with?.map((w) => ({
        x: w.rect.x * s,
        y: w.rect.y * s,
        w: w.rect.w * s,
        h: w.rect.h * s,
        radius: w.radius * s,
        tint: w.tint,
        press: w.press ? { amount: w.press.amount, x: w.press.x * s, y: w.press.y * s } : undefined,
      })),
      fuse: op.with ? FUSE * s : undefined,
    };
  }

  /**
   * Glass marked to fuse that comes within FUSE of other such glass (the same look, as much of it,
   * under the same clip) is drawn as one glass made of all their shapes, where the first of them
   * was, so it melts into its neighbours where they meet.
   */
  private fuseGlass(ops: Op[]): Op[] {
    const idx: number[] = [];
    ops.forEach((op, i) => op.kind === 'glass' && op.fuse && op.style === 'regular' && idx.push(i));
    if (idx.length < 2) return ops;
    const parent = new Map(idx.map((i) => [i, i]));
    const find = (i: number): number => {
      while (parent.get(i) !== i) i = parent.get(i)!;
      return i;
    };
    const gap = (a: Rect, b: Rect) =>
      Math.hypot(Math.max(0, Math.max(a.x, b.x) - Math.min(a.x + a.w, b.x + b.w)), Math.max(0, Math.max(a.y, b.y) - Math.min(a.y + a.h, b.y + b.h)));
    const like = (a: GlassOp, b: GlassOp) =>
      a.night === b.night && n2(a.strength ?? 1) === n2(b.strength ?? 1) && (a.clip ? rs(a.clip) : '') === (b.clip ? rs(b.clip) : '');
    let any = false;
    for (let x = 0; x < idx.length; x++) {
      for (let y = x + 1; y < idx.length; y++) {
        const a = ops[idx[x]] as GlassOp, b = ops[idx[y]] as GlassOp;
        if (!like(a, b) || gap(a.rect, b.rect) >= FUSE) continue;
        const ra = find(idx[x]), rb = find(idx[y]);
        if (ra !== rb) parent.set(Math.max(ra, rb), Math.min(ra, rb));
        any = true;
      }
    }
    if (!any) return ops;
    const groups = new Map<number, number[]>();
    for (const i of idx) {
      const r = find(i);
      groups.set(r, [...(groups.get(r) ?? []), i]);
    }
    const into = new Map<number, GlassOp>();
    const gone = new Set<number>();
    for (const [lead, members] of groups) {
      if (members.length < 2) continue;
      const rest = members.slice(1, MAX_FUSED);
      for (const i of rest) gone.add(i);
      const l = ops[lead] as GlassOp;
      into.set(lead, { ...l, with: rest.map((i) => { const o = ops[i] as GlassOp; return { rect: o.rect, radius: o.radius, tint: o.tint, press: o.press }; }) });
    }
    return ops.flatMap((op, i) => (gone.has(i) ? [] : [into.get(i) ?? op]));
  }

  private boundsOf(op: Op): IRect | null {
    const s = this.dpr;
    let r: IRect | null;
    const turned = (rect: Rect, rot: number, pad = 0) => {
      // A turned rectangle fits in the circle round it.
      if (!rot) return this.dev({ x: rect.x - pad, y: rect.y - pad, w: rect.w + 2 * pad, h: rect.h + 2 * pad });
      const cx = rect.x + rect.w / 2, cy = rect.y + rect.h / 2, rad = Math.hypot(rect.w, rect.h) / 2 + pad;
      return this.dev({ x: cx - rad, y: cy - rad, w: 2 * rad, h: 2 * rad });
    };
    switch (op.kind) {
      case 'desk':
        r = turned(op.rect, 0, (op.blur ?? 0) * 2.6 + 1);
        break;
      case 'rect': {
        const q = Painter.rectReach(op.rect.x, op.rect.y, op.rect.w, op.rect.h, op.style);
        r = turned({ x: q.x0, y: q.y0, w: q.x1 - q.x0, h: q.y1 - q.y0 }, op.style.rotate ?? 0, 1);
        break;
      }
      case 'sprite':
      case 'texture':
        r = turned(op.rect, op.style.rotate ?? 0, 1 + (op.style.blur ?? 0) * 2.6);
        break;
      case 'glass':
        r = this.glass.region(this.glassSpec(op));
        break;
      case 'custom':
        r = this.dev(op.bounds);
        break;
    }
    if (!r) return null;
    r = intersect(r, { x0: 0, y0: 0, x1: this.viewW, y1: this.viewH });
    if (r && op.clip) {
      const c = this.dev(op.clip);
      r = c ? intersect(r, c) : null;
    }
    void s;
    return r;
  }

  /**
   * Draws `ops`, redrawing only what differs from the last call (and what owners reported).
   * Returns the number of rectangles redrawn.
   */
  render(ops: Op[]) {
    const gl = this.gl;
    if (gl.isContextLost()) return 0;
    this.sprites.beginFrame();
    this.glass.beginFrame();
    const placed: Placed[] = [];
    const byKey = new Map<string, Placed>();
    for (const op of this.fuseGlass(ops)) {
      if (byKey.has(op.key)) op.key = `${op.key}#${placed.length}`;
      const p: Placed = { op, sig: this.sigOf(op), bounds: this.boundsOf(op), clip: op.clip ? this.dev(op.clip) : null };
      placed.push(p);
      byKey.set(op.key, p);
    }

    this.groupGlass(placed);

    const screen: IRect = { x0: 0, y0: 0, x1: this.viewW, y1: this.viewH };
    let dirty: { rect: IRect; z: number }[] = [];
    if (this.full) {
      dirty.push({ rect: screen, z: -1 });
    } else {
      const index = new Map<string, number>();
      placed.forEach((p, i) => index.set(p.op.key, i));
      placed.forEach((p, i) => {
        const prev = this.byKey.get(p.op.key);
        if (prev && prev.sig === p.sig) return;
        if (prev?.bounds) dirty.push({ rect: prev.bounds, z: i });
        if (p.bounds) dirty.push({ rect: p.bounds, z: i });
      });
      for (const prev of this.placed) {
        if (!byKey.has(prev.op.key) && prev.bounds) dirty.push({ rect: prev.bounds, z: -1 });
      }
      for (const r of this.reported) {
        const i = index.get(r.key);
        if (i === undefined) continue;
        const p = placed[i];
        const clipped = p.bounds ? intersect(r.rect, p.bounds) : null;
        if (clipped) dirty.push({ rect: clipped, z: i });
      }
      // A change under a glass changes all of it. A glass with none keeps its copy of the page.
      placed.forEach((p, i) => {
        if (p.op.kind !== 'glass' || !p.bounds) return;
        const b = p.bounds;
        if (dirty.some((d) => d.z < i && overlaps(d.rect, b))) {
          dirty.push({ rect: b, z: i });
          return;
        }
        // Only a glass that was here last frame, showing as much of itself: what went on under
        // one that was away, or under the part of it that was out of sight, nobody looked at.
        const was = this.byKey.get(p.op.key);
        const wb = was?.op.kind === 'glass' ? was.bounds : null;
        p.kept = !!wb && wb.x0 === b.x0 && wb.y0 === b.y0 && wb.x1 === b.x1 && wb.y1 === b.y1;
      });
    }
    this.reported = [];

    // What is redrawn is covered by rectangles that do not overlap. A glass's whole region lies in
    // one of them (`whole`), since the glass reads all of it at once; two that overlap are made one,
    // unless one can simply be cut back to where the other begins. So ink drying beside a panel of
    // glass has the panel drawn again, and not everything between the two as well.
    type Piece = IRect & { whole: boolean };
    let rects: Piece[] = [];
    for (const d of dirty) {
      const r = intersect(d.rect, screen);
      if (r) rects.push({ ...r, whole: d.z >= 0 && placed[d.z].op.kind === 'glass' });
    }
    /** `a` less what `b` covers, where that is one rectangle (null: nothing is left). */
    const cut = (a: Piece, b: Piece): Piece | null | undefined => {
      const inX = b.x0 <= a.x0 && b.x1 >= a.x1, inY = b.y0 <= a.y0 && b.y1 >= a.y1;
      if (inX && inY) return null;
      if (inY && b.x0 <= a.x0) return { ...a, x0: b.x1 };
      if (inY && b.x1 >= a.x1) return { ...a, x1: b.x0 };
      if (inX && b.y0 <= a.y0) return { ...a, y0: b.y1 };
      if (inX && b.y1 >= a.y1) return { ...a, y1: b.y0 };
      return undefined;
    };
    const join = (a: Piece, b: Piece): Piece => ({ ...union(a, b), whole: a.whole || b.whole });
    const settle = () => {
      let changed = true;
      while (changed) {
        changed = false;
        outer: for (let i = 0; i < rects.length; i++) {
          for (let j = i + 1; j < rects.length; j++) {
            const a = rects[i], b = rects[j];
            if (!overlaps(a, b, 4)) continue;
            if (overlaps(a, b)) {
              // The one that need not stay whole gives way.
              const [keep, give, gi] = a.whole && !b.whole ? [a, b, j] : [b, a, i];
              const left = give.whole ? undefined : cut(give, keep);
              if (left === null) rects.splice(gi, 1);
              else if (left) rects[gi] = left;
              else {
                rects[i] = join(a, b);
                rects.splice(j, 1);
              }
            } else {
              // Neighbours: one rectangle is cheaper than two, but a glass is not made to take in
              // what merely lies beside it.
              if (a.whole || b.whole) continue;
              rects[i] = join(a, b);
              rects.splice(j, 1);
            }
            changed = true;
            break outer;
          }
        }
      }
    };
    settle();
    // Too many pieces (ink drying in several places at once): the two that cost least to draw as
    // one are joined, until few are left. The whole screen is not given up for them, since that
    // would have every glass on it read the page again.
    while (rects.length > MAX_RECTS) {
      let bi = 0, bj = 1, best = Infinity;
      for (let i = 0; i < rects.length; i++) {
        for (let j = i + 1; j < rects.length; j++) {
          const grow = area(union(rects[i], rects[j])) - area(rects[i]) - area(rects[j]);
          if (grow < best) (best = grow), (bi = i), (bj = j);
        }
      }
      rects[bi] = join(rects[bi], rects[bj]);
      rects.splice(bj, 1);
      settle();
    }
    const total = rects.reduce((s, r) => s + area(r), 0);
    if (total > area(screen) * 0.75) rects = [{ ...screen, whole: true }];
    if (!rects.length) {
      this.placed = placed;
      this.byKey = byKey;
      this.stats = { rects: 0, area: 0, ops: placed.length, drawn: 0 };
      return 0;
    }

    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.viewport(0, 0, this.viewW, this.viewH);
    let drawn = 0;
    for (const R of rects) {
      this.interrupted();
      // Whatever lies under something that hides all of this rectangle is left out.
      const from = this.coverOf(placed, R);
      if (from === 0) {
        gl.enable(gl.SCISSOR_TEST);
        gl.scissor(R.x0, this.viewH - R.y1, R.x1 - R.x0, R.y1 - R.y0);
        gl.disable(gl.BLEND);
        gl.clearColor(0, 0, 0, 1);
        gl.clear(gl.COLOR_BUFFER_BIT);
      }
      const taken = new Set<number>();
      for (let i = from; i < placed.length; i++) {
        const p = placed[i];
        const S = this.scissorIn(p, R);
        if (!S) continue;
        drawn++;
        if (p.op.kind === 'glass') {
          // The first glass of a group to come up takes the page for all of them.
          if (!taken.has(p.group!)) {
            taken.add(p.group!);
            const list: { spec: ReturnType<Compositor['glassSpec']>; scissor: IRect; kept?: boolean }[] = [];
            for (let j = i; j < placed.length && j < p.group! + GROUP_SPAN; j++) {
              const q = placed[j];
              const Sq = q.op.kind === 'glass' && q.group === p.group ? this.scissorIn(q, R) : null;
              if (Sq) list.push({ spec: this.glassSpec(q.op as Extract<Op, { kind: 'glass' }>), scissor: Sq, kept: q.kept });
            }
            this.glass.prepare(list, this.viewW, this.viewH);
          }
          this.glass.draw(this.glassSpec(p.op), this.viewW, this.viewH, S, true);
          this.interrupted();
        } else {
          this.drawOp(p, S);
        }
      }
    }
    gl.disable(gl.SCISSOR_TEST);
    this.full = false;
    this.placed = placed;
    this.byKey = byKey;
    this.glass.prune(new Set(placed.filter((p) => p.op.kind === 'glass').map((p) => p.op.key)));
    this.stats = { rects: rects.length, area: total, ops: placed.length, drawn };
    return rects.length;
  }

  /**
   * The topmost operation that hides everything under it throughout `R`, so that drawing `R` can
   * begin with it: the desk's own surface, or a glass panel whose copy of the page still holds
   * (it is laid on from that copy, whatever the framebuffer has under it). 0 when there is none.
   */
  private coverOf(placed: Placed[], R: IRect): number {
    const s = this.dpr;
    const within = (a: IRect, b: IRect) => a.x0 >= b.x0 && a.y0 >= b.y0 && a.x1 <= b.x1 && a.y1 <= b.y1;
    for (let i = placed.length - 1; i > 0; i--) {
      const p = placed[i], op = p.op;
      if (!p.bounds || !within(R, p.bounds) || (p.clip && !within(R, p.clip))) continue;
      const r = op.rect;
      if (op.kind === 'desk') {
        if ((op.opacity ?? 1) < 1 || op.blur || op.radius) continue;
        if (!within(R, { x0: Math.ceil(r.x * s), y0: Math.ceil(r.y * s), x1: Math.floor((r.x + r.w) * s), y1: Math.floor((r.y + r.h) * s) })) continue;
      } else if (op.kind === 'glass') {
        if (op.style !== 'regular' || op.with || (op.strength ?? 1) < 1 || !p.kept) continue;
        // Inside the shape, clear of its rim and its corners: there the glass is opaque.
        const hx = (r.w * s) / 2, hy = (r.h * s) / 2, cx = r.x * s + hx, cy = r.y * s + hy;
        const rad = Math.min(op.radius * s, hx, hy), margin = 2 + 0.05 * rad;
        const inside = (x: number, y: number) => {
          const qx = Math.abs(x - cx) - hx + rad, qy = Math.abs(y - cy) - hy + rad;
          return Math.hypot(Math.max(qx, 0), Math.max(qy, 0)) + Math.min(Math.max(qx, qy), 0) - rad <= -margin;
        };
        if (!inside(R.x0, R.y0) || !inside(R.x1, R.y0) || !inside(R.x0, R.y1) || !inside(R.x1, R.y1)) continue;
        if (!this.glass.holds(this.glassSpec(op), R, this.viewW, this.viewH)) continue;
      } else continue;
      // A glass over it that takes its copy of the page along with one under it needs that page.
      for (let j = i + 1; j < placed.length; j++) {
        const q = placed[j];
        if (q.op.kind === 'glass' && q.group! < i && !q.kept && q.bounds && overlaps(q.bounds, R)) return 0;
      }
      return i;
    }
    return 0;
  }

  /** Where `p` draws inside the rectangle `R` being redrawn, if anywhere. */
  private scissorIn(p: Placed, R: IRect): IRect | null {
    if (!p.bounds || !overlaps(p.bounds, R)) return null;
    const clipped = p.clip ? intersect(R, p.clip) : R;
    return p.op.kind === 'custom' && clipped ? intersect(clipped, p.bounds) : clipped;
  }

  /**
   * Glass reads the framebuffer, and every read interrupts the drawing (on a phone's GPU, a store
   * and a reload of the whole screen). So glasses that do not show one another take their copies
   * of the page together, when the first of them is reached: a row of buttons costs one
   * interruption, not one each.
   *
   * A glass can join the group of an earlier one when nothing drawn between the two is seen
   * through it. What is, is drawn first, so that glass starts a group of its own. Two things in
   * between are let by though they reach into the margin the glass reads round its shape (never
   * its shape): another glass (a small control's shadow is next to nothing; a larger glass must
   * keep its whole shadow clear of the shape), and what lies on that glass, its icon and label.
   * The grouping depends on the frame's operations alone, not on which part is redrawn, so a glass
   * shows the same whether the whole screen or a corner of it is drawn.
   */
  private groupGlass(placed: Placed[]) {
    const s = this.dpr;
    const shape = (p: Placed): IRect => {
      let { x: x0, y: y0 } = p.op.rect;
      let x1 = x0 + p.op.rect.w, y1 = y0 + p.op.rect.h;
      for (const { rect: r } of (p.op.kind === 'glass' && p.op.with) || []) {
        x0 = Math.min(x0, r.x);
        y0 = Math.min(y0, r.y);
        x1 = Math.max(x1, r.x + r.w);
        y1 = Math.max(y1, r.y + r.h);
      }
      return { x0: Math.floor(x0 * s), y0: Math.floor(y0 * s), x1: Math.ceil(x1 * s), y1: Math.ceil(y1 * s) };
    };
    /** What a glass shows of itself: its shape and, unless it is a small control, its shadow. */
    const footprint = (p: Placed): IRect => {
      const op = p.op as Extract<Op, { kind: 'glass' }>;
      if (op.style !== 'regular' || Math.min(op.rect.w, op.rect.h) > 64) return p.bounds!;
      const f = shape(p), pad = Math.ceil(2 * s);
      return { x0: f.x0 - pad, y0: f.y0 - pad, x1: f.x1 + pad, y1: f.y1 + pad };
    };
    const within = (a: IRect, b: IRect) => a.x0 >= b.x0 && a.y0 >= b.y0 && a.x1 <= b.x1 && a.y1 <= b.y1;
    for (let i = 0; i < placed.length; i++) {
      const lead = placed[i];
      if (lead.op.kind !== 'glass' || lead.group !== undefined) continue;
      lead.group = i;
      if (!lead.bounds) continue;
      for (let j = i + 1; j < placed.length && j < i + GROUP_SPAN; j++) {
        const p = placed[j];
        if (p.op.kind !== 'glass' || p.group !== undefined || !p.bounds) continue;
        const region = p.bounds, own = shape(p);
        let ok = true;
        let under: Placed | null = null; // the glass the operations after it lie on
        for (let k = i; k < j && ok; k++) {
          const q = placed[k];
          if (!q.bounds) continue;
          if (q.op.kind === 'glass') {
            under = q;
            if (overlaps(q.bounds, region) && overlaps(footprint(q), own)) ok = false;
          } else if (overlaps(q.bounds, region)) {
            if (!under || !within(q.bounds, under.bounds!) || overlaps(q.bounds, own) || overlaps(footprint(under), own)) ok = false;
          }
        }
        if (ok) p.group = i;
      }
    }
  }

  /** The scissor the context holds, while only the painter has drawn since it was set. */
  private cut: IRect | null = null;

  private scissor(S: IRect) {
    const c = this.cut;
    if (c && c.x0 === S.x0 && c.y0 === S.y0 && c.x1 === S.x1 && c.y1 === S.y1) return;
    const gl = this.gl;
    if (!c) gl.enable(gl.SCISSOR_TEST);
    gl.scissor(S.x0, this.viewH - S.y1, S.x1 - S.x0, S.y1 - S.y0);
    this.cut = { x0: S.x0, y0: S.y0, x1: S.x1, y1: S.y1 };
  }

  /** Something other than the painter has used the context: nothing it was left holding is taken for granted. */
  private interrupted() {
    this.cut = null;
    this.painter.interrupted();
  }

  private drawOp(p: Placed, S: IRect) {
    const s = this.dpr;
    const op = p.op;
    const r = op.rect;
    switch (op.kind) {
      case 'desk': {
        const t = this.desk.texture(op.name, op.material, op.layout.w, op.layout.h, s);
        this.interrupted();
        this.scissor(S);
        // The texture's first row is its bottom.
        this.painter.drawSprite(t.tex, r.x * s, r.y * s, r.w * s, r.h * s, { uv: [0, 1, 1, 0], radius: (op.radius ?? 0) * s, opacity: op.opacity, blur: op.blur ? op.blur * s : undefined });
        break;
      }
      case 'rect':
        this.scissor(S);
        this.painter.fillRect(r.x * s, r.y * s, r.w * s, r.h * s, op.radius * s, {
          ...op.style,
          blur: op.style.blur ? op.style.blur * s : undefined,
          strokeWidth: (op.style.strokeWidth ?? 1) * s,
          shadow: op.style.shadow ? { ...op.style.shadow, dx: op.style.shadow.dx * s, dy: op.style.shadow.dy * s, blur: op.style.shadow.blur * s } : undefined,
        });
        break;
      case 'sprite': {
        this.scissor(S);
        // Lettering lands on whole device pixels, or it blurs.
        const x = op.style.rotate ? r.x * s : Math.round(r.x * s), y = op.style.rotate ? r.y * s : Math.round(r.y * s);
        this.painter.drawSprite(op.sprite.tex, x, y, r.w * s, r.h * s, { ...op.style, radius: (op.style.radius ?? 0) * s, blur: (op.style.blur ?? 0) * s });
        break;
      }
      case 'texture':
        this.scissor(S);
        this.painter.drawSprite(op.tex, r.x * s, r.y * s, r.w * s, r.h * s, { ...op.style, radius: (op.style.radius ?? 0) * s });
        break;
      case 'glass':
        this.glass.draw(this.glassSpec(op), this.viewW, this.viewH, S);
        this.interrupted();
        break;
      case 'custom':
        this.scissor(S);
        op.drawable.draw(S, this.viewW, this.viewH, s);
        this.interrupted();
        break;
    }
  }

  /** Copies the screen as it is into a texture (first row at the bottom), for a cross-fade. Each
   *  `slot` keeps its own texture, reused by the next snapshot into that slot. */
  snapshot(slot = 0): { tex: WebGLTexture; id: number } {
    const gl = this.gl;
    let s = this.snapshots[slot];
    if (!s || s.w !== this.viewW || s.h !== this.viewH) {
      if (s) gl.deleteTexture(s.tex);
      const tex = gl.createTexture()!;
      gl.bindTexture(gl.TEXTURE_2D, tex);
      gl.texStorage2D(gl.TEXTURE_2D, 1, gl.RGBA8, this.viewW, this.viewH);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
      s = this.snapshots[slot] = { tex, w: this.viewW, h: this.viewH };
    }
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, s.tex);
    gl.copyTexSubImage2D(gl.TEXTURE_2D, 0, 0, 0, 0, 0, this.viewW, this.viewH);
    return { tex: s.tex, id: this.retexture(s.tex) };
  }

  get emptyRect() {
    return EMPTY;
  }
}
