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
    | { kind: 'desk'; rect: Rect; material: DeskMaterial; layout: { w: number; h: number }; name: string; radius?: number }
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
      }
    | { kind: 'custom'; rect: Rect; bounds: Rect; drawable: Drawable; sig: string }
  );

interface Placed {
  op: Op;
  sig: string;
  bounds: IRect | null;
  clip: IRect | null;
}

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
  stats = { rects: 0, area: 0, ops: 0 };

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

  private dev(r: Rect): IRect | null {
    const s = this.dpr;
    const x0 = Math.floor(r.x * s), y0 = Math.floor(r.y * s), x1 = Math.ceil((r.x + r.w) * s), y1 = Math.ceil((r.y + r.h) * s);
    return x1 > x0 && y1 > y0 ? { x0, y0, x1, y1 } : null;
  }

  private sigOf(op: Op): string {
    const c = op.clip ? rs(op.clip) : '';
    switch (op.kind) {
      case 'desk':
        return `d|${rs(op.rect)}|${op.material.id}|${op.material.dark.r}|${op.material.light.g}|${op.layout.w}x${op.layout.h}|${c}`;
      case 'rect': {
        const s = op.style;
        return `r|${rs(op.rect)}|${n2(op.radius)}|${arr(s.fill)}|${arr(s.fill2)}|${arr(s.stroke)}|${s.strokeWidth ?? ''}|${
          s.shadow ? `${s.shadow.dx},${s.shadow.dy},${s.shadow.blur},${arr(s.shadow.color)}` : ''
        }|${n2(s.opacity ?? 1)}|${n2(s.rotate ?? 0)}|${c}`;
      }
      case 'sprite':
        return `s|${op.sprite.id}|${rs(op.rect)}|${arr(op.style.tint)}|${n2(op.style.opacity ?? 1)}|${n2(op.style.rotate ?? 0)}|${arr(op.style.uv)}|${op.style.radius ?? 0}|${c}`;
      case 'texture':
        return `x|${op.texID}|${rs(op.rect)}|${n2(op.style.opacity ?? 1)}|${arr(op.style.uv)}|${op.style.radius ?? 0}|${n2(op.style.rotate ?? 0)}|${c}`;
      case 'glass':
        return `g|${rs(op.rect)}|${n2(op.radius)}|${op.style}|${op.night}|${arr(op.tint)}|${
          op.press ? `${n2(op.press.amount)},${n2(op.press.x)},${n2(op.press.y)}` : ''
        }|${n2(op.strength ?? 1)}|${op.blur ?? 0}|${n2(op.frost ?? 0)}|${n2(op.solid ?? 0)}|${op.knobShadow ? 1 : 0}|${c}`;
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
    };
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
        r = this.dev(op.rect);
        break;
      case 'rect': {
        const q = Painter.rectReach(op.rect.x, op.rect.y, op.rect.w, op.rect.h, op.style);
        r = turned({ x: q.x0, y: q.y0, w: q.x1 - q.x0, h: q.y1 - q.y0 }, op.style.rotate ?? 0, 1);
        break;
      }
      case 'sprite':
      case 'texture':
        r = turned(op.rect, op.style.rotate ?? 0, 1);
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
    for (const op of ops) {
      if (byKey.has(op.key)) op.key = `${op.key}#${placed.length}`;
      const p: Placed = { op, sig: this.sigOf(op), bounds: this.boundsOf(op), clip: op.clip ? this.dev(op.clip) : null };
      placed.push(p);
      byKey.set(op.key, p);
    }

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
      // A change under a glass changes all of it.
      placed.forEach((p, i) => {
        if (p.op.kind !== 'glass' || !p.bounds) return;
        const b = p.bounds;
        if (dirty.some((d) => d.z < i && overlaps(d.rect, b))) dirty.push({ rect: b, z: i });
      });
    }
    this.reported = [];

    // Merge what overlaps, so a glass's whole region lies in one rectangle.
    let rects = dirty.map((d) => intersect(d.rect, screen)).filter((r): r is IRect => !!r);
    let merged = true;
    while (merged) {
      merged = false;
      outer: for (let i = 0; i < rects.length; i++) {
        for (let j = i + 1; j < rects.length; j++) {
          if (overlaps(rects[i], rects[j], 4)) {
            rects[i] = union(rects[i], rects[j]);
            rects.splice(j, 1);
            merged = true;
            break outer;
          }
        }
      }
    }
    const total = rects.reduce((s, r) => s + area(r), 0);
    if (rects.length > 10 || total > area(screen) * 0.75) rects = [screen];
    if (!rects.length) {
      this.placed = placed;
      this.byKey = byKey;
      this.stats = { rects: 0, area: 0, ops: placed.length };
      return 0;
    }

    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.viewport(0, 0, this.viewW, this.viewH);
    for (const R of rects) {
      gl.enable(gl.SCISSOR_TEST);
      gl.scissor(R.x0, this.viewH - R.y1, R.x1 - R.x0, R.y1 - R.y0);
      gl.disable(gl.BLEND);
      gl.clearColor(0, 0, 0, 1);
      gl.clear(gl.COLOR_BUFFER_BIT);
      for (const p of placed) {
        if (!p.bounds || !overlaps(p.bounds, R)) continue;
        let S: IRect | null = R;
        if (p.clip) S = intersect(S, p.clip);
        if (!S) continue;
        this.drawOp(p, S);
      }
    }
    gl.disable(gl.SCISSOR_TEST);
    this.full = false;
    this.placed = placed;
    this.byKey = byKey;
    this.glass.prune(new Set(placed.filter((p) => p.op.kind === 'glass').map((p) => p.op.key)));
    this.stats = { rects: rects.length, area: total, ops: placed.length };
    return rects.length;
  }

  private scissor(S: IRect) {
    const gl = this.gl;
    gl.enable(gl.SCISSOR_TEST);
    gl.scissor(S.x0, this.viewH - S.y1, S.x1 - S.x0, S.y1 - S.y0);
  }

  private drawOp(p: Placed, S: IRect) {
    const s = this.dpr;
    const op = p.op;
    const r = op.rect;
    switch (op.kind) {
      case 'desk': {
        const t = this.desk.texture(op.name, op.material, op.layout.w, op.layout.h, s);
        this.scissor(S);
        // The texture's first row is its bottom.
        this.painter.drawSprite(t.tex, r.x * s, r.y * s, r.w * s, r.h * s, { uv: [0, 1, 1, 0], radius: (op.radius ?? 0) * s });
        break;
      }
      case 'rect':
        this.scissor(S);
        this.painter.fillRect(r.x * s, r.y * s, r.w * s, r.h * s, op.radius * s, {
          ...op.style,
          strokeWidth: (op.style.strokeWidth ?? 1) * s,
          shadow: op.style.shadow ? { ...op.style.shadow, dx: op.style.shadow.dx * s, dy: op.style.shadow.dy * s, blur: op.style.shadow.blur * s } : undefined,
        });
        break;
      case 'sprite': {
        this.scissor(S);
        // Lettering lands on whole device pixels, or it blurs.
        const x = op.style.rotate ? r.x * s : Math.round(r.x * s), y = op.style.rotate ? r.y * s : Math.round(r.y * s);
        this.painter.drawSprite(op.sprite.tex, x, y, r.w * s, r.h * s, { ...op.style, radius: (op.style.radius ?? 0) * s });
        break;
      }
      case 'texture':
        this.scissor(S);
        this.painter.drawSprite(op.tex, r.x * s, r.y * s, r.w * s, r.h * s, { ...op.style, radius: (op.style.radius ?? 0) * s });
        break;
      case 'glass':
        this.glass.draw(this.glassSpec(op), this.viewW, this.viewH, S);
        break;
      case 'custom':
        this.scissor(S);
        op.drawable.draw(S, this.viewW, this.viewH, s);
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
    // A new picture behind the same texture: whatever draws it must count as changed.
    this.texIDs.set(s.tex, this.nextTex++);
    return { tex: s.tex, id: this.textureID(s.tex) };
  }

  get emptyRect() {
    return EMPTY;
  }
}
