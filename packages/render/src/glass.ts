// Draws glass over what is already in the default framebuffer. Each glass keeps its own copy of
// the page under it (and, for the regular glass, small blurred copies), refreshed only where the
// frame redraws: the rest of the copy is still what lies under the glass, so a partial redraw never
// reads the glass's own old picture back. While nothing under a glass changes its copies stand as
// they are: what is drawn over it (a panel's own contents) has it laid on again from them, without
// reading the page or blurring it anew.
import { drawFullscreen, FULLSCREEN_VS, Program, type GL } from './gl';
import { GLASS_BLUR_FS, GLASS_CLEAR_FS, GLASS_DOWN_FS, GLASS_LENS_FS, GLASS_REGULAR_FS } from './shaders/glass';

/** Integer rectangle in device pixels, y running down. */
export interface IRect {
  x0: number;
  y0: number;
  x1: number;
  y1: number;
}

/** `lens`: the lens a held switch or slider knob turns into. */
export type GlassStyle = 'regular' | 'clear' | 'lens';

type RGBA = [number, number, number, number];

/** What dark glass's tint brightens to when held: it turns a light grey. */
const PRESS_LIFT: RGBA = [0.42, 0.42, 0.42, 0.32];
/** How far a press's light leans towards the finger, as a share of the glass's smaller side. */
const PRESS_LEAN = 0.18;
/** The white a press adds, at the light's centre and at its reach. */
/** The most shapes one glass can be made of. As MAX_PARTS in the shader. */
export const MAX_GLASS_PARTS = 8;

function lift(tint: RGBA | undefined, amount: number): RGBA {
  // No tint of its own: lift from the grey itself, so the glass is not darkened on the way.
  const from: RGBA = tint ?? [PRESS_LIFT[0], PRESS_LIFT[1], PRESS_LIFT[2], 0];
  return from.map((v, i) => v + (PRESS_LIFT[i] - v) * amount) as RGBA;
}

/** One of the shapes a regular glass is made of, in device pixels. */
export interface GlassPart {
  x: number;
  y: number;
  w: number;
  h: number;
  radius: number;
  tint?: [number, number, number, number];
  press?: { amount: number; x: number; y: number };
}

export interface GlassSpec {
  /** Identifies the glass from frame to frame, so its copy of the page can be kept. */
  key: string;
  /** The shape in device pixels, y running down. */
  x: number;
  y: number;
  w: number;
  h: number;
  radius: number;
  style: GlassStyle;
  /** The dark appearance. */
  night: boolean;
  tint?: [number, number, number, number];
  /** Clear glass only: frosts what is seen through it with a Gaussian of this sigma (dp). */
  blur?: number;
  /** A press: how far in (0…1) and where the finger is, in device pixels. */
  press?: { amount: number; x: number; y: number };
  /** How much of the glass there is, for glass that fades in and out. */
  strength?: number;
  /**
   * Regular glass only: more shapes the glass is made of besides its own (at most
   * MAX_GLASS_PARTS in all). They flow into one another where they come within `fuse` device px.
   */
  with?: GlassPart[];
  fuse?: number;
  /** Lens only: 0 clear, 1 frosted white (the lens forming from, or going back to, a knob). */
  frost?: number;
  /** Lens only: 0 glass, 1 the plain white knob it grows from and goes back to (one element
   * throughout, so there is nothing to cross-fade). */
  solid?: number;
  /** Lens only: when solid, cast the slider knob's soft shadow. */
  knobShadow?: boolean;
}

/** Blurs every regular glass keeps of the page, in dp, as in GlassOptics. */
const FILL_SIGMA_DP = 16;
const PANEL_SIGMA_DP = 6.8;
const EDGE_SIGMA_DP = 5;
/** What reducing to a quarter and reading back blurs by, as a variance in px. */
const SPENT = (16 - 1) / 12 + 16 / 6;

class Tex {
  tex: WebGLTexture;
  fbo: WebGLFramebuffer | null = null;
  constructor(
    private gl: GL,
    readonly w: number,
    readonly h: number,
    withFBO: boolean,
  ) {
    this.tex = gl.createTexture()!;
    gl.bindTexture(gl.TEXTURE_2D, this.tex);
    gl.texStorage2D(gl.TEXTURE_2D, 1, gl.RGBA8, w, h);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    if (withFBO) {
      this.fbo = gl.createFramebuffer()!;
      gl.bindFramebuffer(gl.FRAMEBUFFER, this.fbo);
      gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, this.tex, 0);
      gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    }
  }
  dispose() {
    this.gl.deleteTexture(this.tex);
    if (this.fbo) this.gl.deleteFramebuffer(this.fbo);
  }
}

/** One glass's copy of the page, taken and waiting to be drawn through. */
interface Shot {
  spec: GlassSpec;
  cache: GlassCache;
  region: IRect;
  out: IRect;
  regular: boolean;
  frost: boolean;
  qMaxX: number;
  qMaxY: number;
}

const contains = (a: IRect, b: IRect) => a.x0 <= b.x0 && a.y0 <= b.y0 && a.x1 >= b.x1 && a.y1 >= b.y1;

class GlassCache {
  region: IRect | null = null;
  /** The part of `region` where the copy is the page as it now lies under the glass. */
  covered: IRect | null = null;
  /** The blurred copies were made for a glass of this kind (see `blurs`). */
  blurred = '';
  qMaxX = 0;
  qMaxY = 0;
  shot: Shot | null = null;
  sharp: Tex | null = null;
  quarter: Tex[] = []; // down, scratch, edge, panel, wide
  used = 0;

  constructor(private gl: GL) {}

  /** Makes room for `region`; true when the old copy no longer applies. */
  fit(r: IRect, regular: boolean) {
    const w = r.x1 - r.x0, h = r.y1 - r.y0;
    const same = this.region && this.region.x0 === r.x0 && this.region.y0 === r.y0 && this.region.x1 === r.x1 && this.region.y1 === r.y1;
    if (!this.sharp || this.sharp.w < w || this.sharp.h < h) {
      this.sharp?.dispose();
      // Some slack, so a glass that grows a little as it moves does not reallocate every frame.
      this.sharp = new Tex(this.gl, Math.ceil(w * 1.15) + 8, Math.ceil(h * 1.15) + 8, false);
      this.covered = null;
    }
    if (regular) {
      const qw = Math.ceil(this.sharp.w / 4), qh = Math.ceil(this.sharp.h / 4);
      if (!this.quarter.length || this.quarter[0].w < qw || this.quarter[0].h < qh) {
        for (const t of this.quarter) t.dispose();
        this.quarter = Array.from({ length: 5 }, () => new Tex(this.gl, qw, qh, true));
        this.covered = null;
      }
    }
    this.region = { ...r };
    // Moved or resized, the copy is of somewhere else.
    if (!same) this.covered = null;
    return !same;
  }

  dispose() {
    this.sharp?.dispose();
    for (const t of this.quarter) t.dispose();
    this.sharp = null;
    this.quarter = [];
    this.covered = null;
  }
}

const intersect = (a: IRect, b: IRect): IRect | null => {
  const r = { x0: Math.max(a.x0, b.x0), y0: Math.max(a.y0, b.y0), x1: Math.min(a.x1, b.x1), y1: Math.min(a.y1, b.y1) };
  return r.x1 > r.x0 && r.y1 > r.y0 ? r : null;
};

export class GlassRenderer {
  /** Device pixels per CSS pixel (the dp of the Android original). */
  density = 1;
  private regular: Program;
  private clear: Program;
  private lens: Program;
  private down: Program;
  private blur: Program;
  private vao: WebGLVertexArrayObject;
  private caches = new Map<string, GlassCache>();
  private frame = 0;

  constructor(readonly gl: GL) {
    this.regular = new Program(gl, FULLSCREEN_VS, GLASS_REGULAR_FS);
    this.clear = new Program(gl, FULLSCREEN_VS, GLASS_CLEAR_FS);
    this.lens = new Program(gl, FULLSCREEN_VS, GLASS_LENS_FS);
    this.down = new Program(gl, FULLSCREEN_VS, GLASS_DOWN_FS);
    this.blur = new Program(gl, FULLSCREEN_VS, GLASS_BLUR_FS);
    this.vao = gl.createVertexArray()!;
  }

  /** The pixels a glass reads and draws on: its shape, its shadow, and the page its rim bends in. */
  region(s: GlassSpec): IRect {
    let r = this.regionOf(s, s);
    for (const w of s.with ?? []) {
      const o = this.regionOf(s, w);
      r = { x0: Math.min(r.x0, o.x0), y0: Math.min(r.y0, o.y0), x1: Math.max(r.x1, o.x1), y1: Math.max(r.y1, o.y1) };
    }
    return r;
  }

  private regionOf(spec: GlassSpec, s: { x: number; y: number; w: number; h: number }): IRect {
    const D = this.density;
    const side = Math.min(s.w, s.h) / D;
    let pad: number;
    if (spec.style === 'regular') {
      const t = Math.min(1, Math.max(0, (side - 64) / 96));
      const sig = 4 + 20 * t;
      pad = Math.max(16, 0.35 * side, (1.9 + 0.9 * t) * sig + 8) * D;
    } else {
      pad = (32 + 10) * D;
    }
    pad += 2;
    return { x0: Math.floor(s.x - pad), y0: Math.floor(s.y - pad), x1: Math.ceil(s.x + s.w + pad), y1: Math.ceil(s.y + s.h + pad) };
  }

  /** Marks the start of a frame; caches not drawn for a while are let go. */
  beginFrame() {
    this.frame++;
  }

  /**
   * Lets go of every glass that has not been on screen for a while. Not at once: a control that
   * scrolls out of sight and back (or closes and opens again) would make its textures anew each
   * time.
   */
  prune(keep: Set<string>) {
    for (const [k, c] of this.caches) {
      if (keep.has(k)) c.used = this.frame;
      else if (this.frame - c.used > 120) {
        c.dispose();
        this.caches.delete(k);
      }
    }
  }

  /**
   * Takes what lies under each glass into its copy of the page, then blurs the copies: every read
   * of the framebuffer first, so drawing into it is interrupted once for all of them rather than
   * once for each (on a tile-based GPU every interruption stores and reloads the whole screen).
   * `draw` with `prepared` then lays each glass on. Whatever is in the framebuffer inside a glass's
   * scissor must be the page as it lies under that glass, unless the glass is marked `kept`:
   * nothing under it has changed since its copy was taken, so wherever that copy still covers the
   * scissor it is used as it is, and the framebuffer is not read at all.
   */
  prepare(list: { spec: GlassSpec; scissor: IRect; kept?: boolean }[], viewW: number, viewH: number) {
    const gl = this.gl;
    const shots: Shot[] = [];
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.disable(gl.SCISSOR_TEST);
    gl.disable(gl.BLEND);
    gl.activeTexture(gl.TEXTURE0);
    for (const { spec: s, scissor, kept } of list) {
      const cache = this.caches.get(s.key) ?? new GlassCache(gl);
      this.caches.set(s.key, cache);
      cache.shot = null;
      const region = intersect(this.region(s), { x0: 0, y0: 0, x1: viewW, y1: viewH });
      const out = region && intersect(region, scissor);
      if (!region || !out) continue;
      const regular = s.style === 'regular';
      const frost = !regular && (s.blur ?? 0) > 0;
      cache.used = this.frame;
      const had = cache.covered;
      const moved = cache.fit(region, regular || frost);
      const blurred = this.blurKind(s, regular, frost);
      if (kept && !moved && cache.covered && contains(cache.covered, out) && cache.blurred === blurred) {
        cache.shot = { spec: s, cache, region, out, regular, frost, qMaxX: cache.qMaxX, qMaxY: cache.qMaxY };
        continue;
      }
      gl.bindTexture(gl.TEXTURE_2D, cache.sharp!.tex);
      gl.copyTexSubImage2D(gl.TEXTURE_2D, 0, out.x0 - region.x0, region.y1 - out.y1, out.x0, viewH - out.y1, out.x1 - out.x0, out.y1 - out.y0);
      // The page under it unchanged, what was copied before still holds beside what is copied now.
      cache.covered = kept && !moved && had && cache.covered && contains(had, out) ? had : out;
      cache.blurred = blurred;
      const shot: Shot = { spec: s, cache, region, out, regular, frost, qMaxX: 0, qMaxY: 0 };
      cache.shot = shot;
      shots.push(shot);
    }
    if (shots.length) {
      gl.bindVertexArray(this.vao);
      for (const shot of shots) {
        this.blurs(shot.spec, shot);
        shot.cache.qMaxX = shot.qMaxX;
        shot.cache.qMaxY = shot.qMaxY;
      }
    }
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.viewport(0, 0, viewW, viewH);
  }

  /**
   * True when `s`, drawn inside `scissor` with nothing changed under it, would be laid on from the
   * copies it has: the page under it need not be in the framebuffer at all.
   */
  holds(s: GlassSpec, scissor: IRect, viewW: number, viewH: number) {
    const cache = this.caches.get(s.key);
    if (!cache?.covered || !cache.region || !cache.sharp) return false;
    const region = intersect(this.region(s), { x0: 0, y0: 0, x1: viewW, y1: viewH });
    const out = region && intersect(region, scissor);
    if (!region || !out) return false;
    const r = cache.region;
    if (r.x0 !== region.x0 || r.y0 !== region.y0 || r.x1 !== region.x1 || r.y1 !== region.y1) return false;
    const regular = s.style === 'regular';
    return contains(cache.covered, out) && cache.blurred === this.blurKind(s, regular, !regular && (s.blur ?? 0) > 0);
  }

  /** Which blurred copies a glass looks through: they are made again when this changes. */
  private blurKind(s: GlassSpec, regular: boolean, frost: boolean) {
    if (frost) return `f${s.blur}`;
    if (!regular) return '';
    return Math.min(s.w, s.h) / this.density > 64 ? 'panel' : 'control';
  }

  /** The small blurred copies a regular (or frosted) glass looks through. */
  private blurs(s: GlassSpec, shot: Shot) {
    const gl = this.gl;
    const { cache, region, regular, frost } = shot;
    if (!regular && !frost) return;
    const rw = region.x1 - region.x0, rh = region.y1 - region.y0;
    const sharp = cache.sharp!;
    const cov = cache.covered ?? region;
    const cMinX = Math.max(0.5, cov.x0 - region.x0 + 0.5) / sharp.w;
    const cMinY = Math.max(0.5, region.y1 - cov.y1 + 0.5) / sharp.h;
    const cMaxX = Math.min(rw - 0.5, cov.x1 - region.x0 - 0.5) / sharp.w;
    const cMaxY = Math.min(rh - 0.5, region.y1 - cov.y0 - 0.5) / sharp.h;
    const side = Math.min(s.w, s.h) / this.density;
    const [q0, tmp, edge, panel, wide] = cache.quarter;
    const qw = Math.ceil(rw / 4), qh = Math.ceil(rh / 4);
    const qMinX = Math.max(0.5, (cov.x0 - region.x0) / 4 + 0.5) / q0.w;
    const qMinY = Math.max(0.5, (region.y1 - cov.y1) / 4 + 0.5) / q0.h;
    const qMaxX = (shot.qMaxX = Math.min(qw - 0.5, (cov.x1 - region.x0) / 4 - 0.5) / q0.w);
    const qMaxY = (shot.qMaxY = Math.min(qh - 0.5, (region.y1 - cov.y0) / 4 - 0.5) / q0.h);
    gl.viewport(0, 0, qw, qh);
    gl.bindFramebuffer(gl.FRAMEBUFFER, q0.fbo);
    this.down.use().f2('uTexel', 1 / sharp.w, 1 / sharp.h).f2('uMaxUV', Math.max(cMinX, cMaxX), Math.max(cMinY, cMaxY)).tex('uSrc', 0, sharp.tex);
    drawFullscreen(gl);
    const blurInto = (dst: Tex, sigmaDP: number) => {
      const sigmaPx = sigmaDP * this.density;
      const sigma = Math.sqrt(Math.max(sigmaPx * sigmaPx - SPENT, 0)) / 4;
      this.blur
        .use()
        .f2('uMinUV', qMinX, qMinY)
        .f2('uMaxUV', Math.max(qMinX, qMaxX), Math.max(qMinY, qMaxY))
        .f1('uSigma', sigma);
      gl.bindFramebuffer(gl.FRAMEBUFFER, tmp.fbo);
      this.blur.f2('uStep', 1 / q0.w, 0).tex('uSrc', 0, q0.tex);
      drawFullscreen(gl);
      gl.bindFramebuffer(gl.FRAMEBUFFER, dst.fbo);
      this.blur.f2('uStep', 0, 1 / q0.h).tex('uSrc', 0, tmp.tex);
      drawFullscreen(gl);
    };
    if (frost) {
      blurInto(panel, s.blur!);
    } else {
      blurInto(edge, EDGE_SIGMA_DP);
      if (side > 64) blurInto(panel, PANEL_SIGMA_DP);
      blurInto(wide, FILL_SIGMA_DP);
    }
  }

  /**
   * Draws `s` over the default framebuffer, whose size is `viewW`×`viewH`, inside `scissor`. Unless
   * it was `prepared` (see `prepare`) with this scissor, what is in the framebuffer inside `scissor`
   * must be the page as it lies under this glass.
   */
  draw(s: GlassSpec, viewW: number, viewH: number, scissor: IRect, prepared = false) {
    const gl = this.gl;
    if (!prepared) this.prepare([{ spec: s, scissor }], viewW, viewH);
    const cache = this.caches.get(s.key);
    const shot = cache?.shot;
    if (!cache || !shot) return;
    cache.shot = null;
    const { region, out, regular, frost, qMaxX, qMaxY } = shot;
    const rw = region.x1 - region.x0, rh = region.y1 - region.y0;
    const sharp = cache.sharp!;
    const side = Math.min(s.w, s.h) / this.density;
    gl.bindVertexArray(this.vao);

    const sMaxX = (rw - 0.5) / sharp.w, sMaxY = (rh - 0.5) / sharp.h;
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.viewport(0, 0, viewW, viewH);
    gl.enable(gl.SCISSOR_TEST);
    gl.scissor(out.x0, viewH - out.y1, out.x1 - out.x0, out.y1 - out.y0);
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);

    const D = this.density;
    const r = Math.max(0.001, Math.min(s.radius, s.w / 2, s.h / 2));
    const hx = s.w / 2, hy = s.h / 2;
    const strength = s.strength ?? 1;
    const p = regular ? this.regular : s.style === 'lens' ? this.lens : this.clear;
    p.use()
      .f4('uSrc', [region.x0, viewH - region.y1, 1 / sharp.w, 1 / sharp.h])
      .f4('uSrcMax', [sMaxX, sMaxY, qMaxX, qMaxY])
      .f2('uQScale', regular || frost ? 1 / (4 * cache.quarter[0].w) : 0, regular || frost ? 1 / (4 * cache.quarter[0].h) : 0)
      .f1('uViewH', viewH)
      .f1('uStrength', strength)
      .tex('uSharp', 0, sharp.tex);
    if (!regular) p.f2('uCenter', s.x + hx, s.y + hy).f2('uInner', hx - r, hy - r).f4('uTint', s.tint ?? [0, 0, 0, 0]);

    if (regular) {
      const [, , edge, panel, wide] = cache.quarter;
      const t = Math.min(1, Math.max(0, (side - 64) / 96));
      const sig = 4 + 20 * t;
      this.parts(p, [s, ...(s.with ?? [])].slice(0, MAX_GLASS_PARTS), s.night);
      p.f1('uFuse', Math.max(1e-3, s.fuse ?? 0))
        .f1('uSide', side)
        .f3('uShadow', 0.3 * (0.04 + (s.night ? 0.56 : 0.36) * t), 1 / sig, (1.9 + 0.9 * t) * sig)
        .f1('uDensity', D)
        .f1('uNight', s.night ? 1 : 0)
        .f1('uVeil', s.night ? 0 : 0.75)
        .tex('uWide', 1, wide.tex)
        .tex('uPanel', 2, side > 64 ? panel.tex : wide.tex)
        .tex('uEdge', 3, edge.tex);
    } else if (s.style === 'lens') {
      p.f1('uRadius', r).f1('uD', D).f2('uZoom', 1.14, 1.31).f1('uNight', s.night ? 1 : 0).f1('uFrost', s.frost ?? 0).f1('uSolid', s.solid ?? 0).f1('uKnobShadow', s.knobShadow ? 1 : 0);
    } else {
      const thickness = Math.min(s.w, s.h);
      const lw = 0.7 * D;
      const highlight = Math.min(thickness * 0.22, 3.6 * D);
      const insetReach = Math.min(thickness * 0.27, 17 * D);
      const band = Math.max(Math.min(thickness * 0.3, 18 * D), 1e-4);
      const depth = Math.min(thickness * 0.375, 22 * D);
      const clearEdge = side > 100;
      p.f1('uRadius', r)
        .f1('uInvBand', 1 / band)
        .f1('uDepth', depth * strength)
        .f1('uDispersion', 0.04)
        .f1('uCyan', 0.12 * strength)
        .f4('uRim', [1, 1, 1, s.night ? 0.2 : 1])
        .f4('uLine', [0, 0, 0, s.night ? 0.35 : 0.32])
        .f1('uLineWidth', lw)
        .f1('uHighlightLimit', lw * 2 + highlight * 7.5)
        .f4(
          'uDecay',
          clearEdge
            ? [1 / Math.max(highlight * 0.26, 0.35 * lw), 1 / Math.max(highlight * 0.32, 0.35 * lw), 1 / Math.max(highlight * 0.85, 1), 1]
            : [1 / Math.max(highlight * 0.75, 1e-4), 1 / Math.max(highlight, 1e-4), 0, 0],
        )
        .f4('uInset', [0.024, insetReach, insetReach * 0.45, 0])
        .f2('uInsetY', s.y, 1 / Math.max(s.h, 1e-4))
        .f3('uShadow', 0.022, 32 * D, 10 * D)
        .f1('uFrost', frost ? 1 : 0)
        .tex('uBlur', 1, frost ? cache.quarter[3].tex : sharp.tex);
    }
    drawFullscreen(gl);
    gl.disable(gl.SCISSOR_TEST);
    gl.disable(gl.BLEND);
  }

  private partBuf = new Float32Array(4 * MAX_GLASS_PARTS);
  private roundBuf = new Float32Array(4 * MAX_GLASS_PARTS);
  private tintBuf = new Float32Array(4 * MAX_GLASS_PARTS);
  private pressBuf = new Float32Array(4 * MAX_GLASS_PARTS);

  /** Hands the regular glass its parts: shape, tint and press of each. */
  private parts(p: Program, list: GlassPart[], night: boolean) {
    const n = list.length;
    const part = this.partBuf, round = this.roundBuf, tint = this.tintBuf, press = this.pressBuf;
    part.fill(0); round.fill(0); tint.fill(0); press.fill(0);
    list.forEach((s, i) => {
      const hx = s.w / 2, hy = s.h / 2;
      const r = Math.max(0.001, Math.min(s.radius, hx, hy));
      const cx = s.x + hx, cy = s.y + hy;
      const o = 4 * i;
      part[o] = cx; part[o + 1] = cy; part[o + 2] = hx - r; part[o + 3] = hy - r;
      round[o] = r;
      round[o + 1] = Math.min(1, Math.max(0, (hx - r) / (0.45 * r)));
      round[o + 2] = Math.min(1, Math.max(0, (hy - r) / (0.45 * r)));
      const t = night && s.press ? lift(s.tint, s.press.amount) : s.tint ?? [0, 0, 0, 0];
      tint[o] = t[0]; tint[o + 1] = t[1]; tint[o + 2] = t[2]; tint[o + 3] = t[3];
      if (s.press) {
        const dx = s.press.x - cx, dy = s.press.y - cy;
        const d = Math.hypot(dx, dy), lean = Math.min(s.w, s.h) * PRESS_LEAN;
        const k = d > lean ? lean / d : 1;
        press[o] = s.press.amount;
        press[o + 1] = cx + dx * k;
        press[o + 2] = cy + dy * k;
        press[o + 3] = 1 / Math.max(1, s.w, s.h);
      }
    });
    const gl = this.gl;
    p.i1('uCount', n);
    gl.uniform4fv(p.loc('uPart'), part);
    gl.uniform4fv(p.loc('uPartR'), round);
    gl.uniform4fv(p.loc('uPartT'), tint);
    gl.uniform4fv(p.loc('uPartP'), press);
  }

  dispose() {
    for (const c of this.caches.values()) c.dispose();
    this.caches.clear();
    this.gl.deleteVertexArray(this.vao);
  }
}
