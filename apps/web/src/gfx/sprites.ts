import { ICONS } from './icons';

// Text, icons and other small pictures, drawn once with Canvas 2D and kept as textures. Lettering
// and icons are drawn in white and tinted when drawn, so one texture serves every colour.

export interface Sprite {
  readonly id: number;
  tex: WebGLTexture;
  /** Size in CSS px, including `pad` on every side. */
  w: number;
  h: number;
  /** Room left round the drawing (for shadows and glyphs that overhang), CSS px. */
  pad: number;
}

export interface TextStyle {
  size: number;
  weight?: number;
  serif?: boolean;
  /** Extra room between letters, px. */
  spacing?: number;
}

export interface TextSprite extends Sprite {
  /** Width of the text itself. */
  advance: number;
  ascent: number;
  descent: number;
}

const SERIF = '"Songti SC", "STSong", "Noto Serif SC", "Source Han Serif SC", serif';
const SANS = '-apple-system, BlinkMacSystemFont, "PingFang SC", "Hiragino Sans GB", "Noto Sans SC", sans-serif';

export const fontOf = (s: TextStyle) => `${s.weight ?? 400} ${s.size}px ${s.serif ? SERIF : SANS}`;

interface Entry {
  sprite: Sprite;
  bytes: number;
  used: number;
}

export class SpriteCache {
  dpr = 1;
  private entries = new Map<string, Entry>();
  private scratch: HTMLCanvasElement | OffscreenCanvas;
  private ctx: CanvasRenderingContext2D | OffscreenCanvasRenderingContext2D;
  private measureCtx: CanvasRenderingContext2D;
  private nextID = 1;
  private frame = 0;
  private bytes = 0;
  private readonly budget = 192 << 20;
  /** What each piece of lettering measures: setting a canvas's font and measuring is slow (most of
   *  all in Safari), and the same few labels are asked for every frame. */
  private measured = new Map<string, { width: number; ascent: number; descent: number }>();

  constructor(private gl: WebGL2RenderingContext) {
    this.scratch = typeof OffscreenCanvas !== 'undefined' ? new OffscreenCanvas(1, 1) : document.createElement('canvas');
    this.ctx = this.scratch.getContext('2d', { willReadFrequently: false })! as CanvasRenderingContext2D;
    this.measureCtx = document.createElement('canvas').getContext('2d')!;
  }

  beginFrame() {
    this.frame++;
  }

  private upload(source: TexImageSource, w: number, h: number, existing?: WebGLTexture, mipmaps = false): WebGLTexture {
    const gl = this.gl;
    const tex = existing ?? gl.createTexture()!;
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, tex);
    gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, true);
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, source);
    gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
    if (mipmaps) gl.generateMipmap(gl.TEXTURE_2D);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, mipmaps ? gl.LINEAR_MIPMAP_LINEAR : gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    void w;
    void h;
    return tex;
  }

  private store(key: string, sprite: Sprite, bytes: number) {
    this.entries.set(key, { sprite, bytes, used: this.frame });
    this.bytes += bytes;
    if (this.bytes > this.budget) this.evict();
  }

  private evict() {
    // Oldest first, never what this frame uses.
    const list = [...this.entries.entries()].sort((a, b) => a[1].used - b[1].used);
    for (const [k, e] of list) {
      if (this.bytes <= this.budget * 0.7 || e.used >= this.frame - 1) break;
      this.gl.deleteTexture(e.sprite.tex);
      this.entries.delete(k);
      this.bytes -= e.bytes;
    }
  }

  /** Drops a sprite now, as when what it shows has changed for good. */
  drop(key: string) {
    const e = this.entries.get(key);
    if (!e) return;
    this.gl.deleteTexture(e.sprite.tex);
    this.bytes -= e.bytes;
    this.entries.delete(key);
  }

  /**
   * A picture `w`×`h` CSS px with `pad` round it, drawn by `draw` (in CSS px, origin at the
   * picture's top left) the first time `key` is asked for.
   */
  get(key: string, w: number, h: number, draw: (ctx: CanvasRenderingContext2D) => void, pad = 0): Sprite {
    const e = this.entries.get(key);
    if (e) {
      e.used = this.frame;
      return e.sprite;
    }
    const s = this.dpr;
    const pw = Math.max(1, Math.ceil((w + 2 * pad) * s)), ph = Math.max(1, Math.ceil((h + 2 * pad) * s));
    this.scratch.width = pw;
    this.scratch.height = ph;
    const ctx = this.ctx as CanvasRenderingContext2D;
    ctx.setTransform(s, 0, 0, s, pad * s, pad * s);
    ctx.clearRect(-pad, -pad, w + 2 * pad, h + 2 * pad);
    draw(ctx);
    const tex = this.upload(this.scratch, pw, ph);
    const sprite: Sprite = { id: this.nextID++, tex, w: pw / s, h: ph / s, pad };
    this.store(key, sprite, pw * ph * 4);
    return sprite;
  }

  measure(text: string, style: TextStyle) {
    const key = `${style.weight ?? 400}|${style.size}|${style.serif ? 1 : 0}|${style.spacing ?? 0}|${text}`;
    const known = this.measured.get(key);
    if (known) return known;
    // Text being typed leaves a measurement behind for every keystroke.
    if (this.measured.size > 4000) this.measured.clear();
    const ctx = this.measureCtx;
    ctx.font = fontOf(style);
    (ctx as CanvasRenderingContext2D & { letterSpacing?: string }).letterSpacing = `${style.spacing ?? 0}px`;
    const m = ctx.measureText(text);
    // Everything is laid out from the top of the text's box, and the lettering sits on a baseline
    // `ascent` under it: so that distance has to be the same everywhere. It is the font's own where
    // the fonts the layout was made with are there (Songti and the system's sans, on Apple's
    // systems); where another font stands in (Android has neither), its box is higher or lower by
    // a few pixels, and every label would sit off its button by as much. There the box of the
    // fonts meant is used: characters lie alike about the baseline in all of them.
    const want = style.serif ? { ascent: 1.06, descent: 0.34 } : { ascent: 0.95, descent: 0.2 };
    const has = m.fontBoundingBoxAscent, hasD = m.fontBoundingBoxDescent;
    const own = has !== undefined && hasD !== undefined && Math.abs(has / style.size - want.ascent) < 0.04;
    const ascent = own ? has : Math.round(style.size * want.ascent);
    const descent = own ? hasD : Math.round(style.size * want.descent);
    const result = { width: m.width, ascent, descent };
    this.measured.set(key, result);
    return result;
  }

  /** White lettering; draw it with a tint. The sprite's top left is `pad` up and left of the text box. */
  text(text: string, style: TextStyle): TextSprite {
    const key = `t|${fontOf(style)}|${style.spacing ?? 0}|${text}`;
    const m = this.measure(text, style);
    const pad = 2;
    const sprite = this.get(
      key,
      Math.ceil(m.width),
      Math.ceil(m.ascent + m.descent),
      (ctx) => {
        ctx.font = fontOf(style);
        (ctx as CanvasRenderingContext2D & { letterSpacing?: string }).letterSpacing = `${style.spacing ?? 0}px`;
        ctx.fillStyle = '#fff';
        ctx.textBaseline = 'alphabetic';
        ctx.fillText(text, 0, m.ascent);
      },
      pad,
    );
    return { ...sprite, advance: m.width, ascent: m.ascent, descent: m.descent };
  }

  /** A white icon `size` px square. MingCute's icons come in one weight; `weight` is kept for callers. */
  icon(name: string, size: number, weight = 2): Sprite {
    void weight;
    return this.get(
      `i|${name}|${size}`,
      size,
      size,
      (ctx) => {
        const k = size / 24;
        ctx.scale(k, k);
        ctx.fillStyle = '#fff';
        ctx.fill(new Path2D(ICONS[name] ?? ''));
      },
      1,
    );
  }

  /** An image (a decoded thumbnail) as a texture, kept under `key`. */
  image(key: string, source: ImageBitmap | HTMLImageElement): Sprite {
    const e = this.entries.get(key);
    if (e) {
      e.used = this.frame;
      return e.sprite;
    }
    const w = source.width, h = source.height;
    // Thumbnails are shown well under their size: with mipmaps they neither shimmer as they scroll
    // nor make the GPU read all over a large texture for a small picture.
    const tex = this.upload(source, w, h, undefined, true);
    const sprite: Sprite = { id: this.nextID++, tex, w: w / this.dpr, h: h / this.dpr, pad: 0 };
    this.store(key, sprite, Math.ceil((w * h * 4 * 4) / 3));
    return sprite;
  }

  has(key: string) {
    return this.entries.has(key);
  }

  /** Returns an already-cached sprite and marks it used this frame, or null if absent/evicted. */
  getExisting(key: string): Sprite | null {
    const e = this.entries.get(key);
    if (!e) return null;
    e.used = this.frame;
    return e.sprite;
  }

  /** Every sprite is drawn again at the new scale when next asked for. */
  clear() {
    for (const e of this.entries.values()) this.gl.deleteTexture(e.sprite.tex);
    this.entries.clear();
    this.bytes = 0;
  }
}
