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

// Icons on a 24 grid, stroked. Circles are written as two arcs.
const circle = (cx: number, cy: number, r: number) => `M${cx - r} ${cy}a${r} ${r} 0 1 0 ${2 * r} 0a${r} ${r} 0 1 0 ${-2 * r} 0`;
export const ICONS: Record<string, string> = {
  back: 'M15 5l-7 7 7 7',
  undo: 'M9 14L4 9l5-5M4 9h10.5a5.5 5.5 0 010 11H11',
  redo: 'M15 14l5-5-5-5M20 9H9.5a5.5 5.5 0 000 11H13',
  share: 'M12 3v12M7 8l5-5 5 5M5 13v6a2 2 0 002 2h10a2 2 0 002-2v-6',
  newSheet: 'M14 3H7a2 2 0 00-2 2v14a2 2 0 002 2h10a2 2 0 002-2V8zM14 3v5h5M12 11v6M9 14h6',
  desk: 'M12 3l9 5-9 5-9-5zM3 13l9 5 9-5M3 17.5l9 5 9-5',
  pen: 'M14.5 4.5l5 5L9 20H4v-5zM12.5 6.5l5 5',
  palette:
    'M12 3a9 9 0 100 18c1.1 0 1.7-.8 1.7-1.7 0-.5-.2-.9-.5-1.2-.3-.3-.5-.7-.5-1.2 0-.9.8-1.7 1.7-1.7H17a4 4 0 004-4c0-4.4-4-8.2-9-8.2z' +
    circle(7.5, 11, 1) +
    circle(10.5, 7, 1) +
    circle(15, 7.5, 1),
  refresh: 'M20 11a8 8 0 00-14.3-4.9L4 8M4 4v4h4M4 13a8 8 0 0014.3 4.9L20 16M20 20v-4h-4',
  shrink: 'M4 14h6v6M20 10h-6V4M14 10l7-7M3 21l7-7',
  plus: 'M12 5v14M5 12h14',
  minus: 'M5 12h14',
  folder: 'M3 7a2 2 0 012-2h4l2 2h8a2 2 0 012 2v8a2 2 0 01-2 2H5a2 2 0 01-2-2z',
  folderPlus: 'M3 7a2 2 0 012-2h4l2 2h8a2 2 0 012 2v8a2 2 0 01-2 2H5a2 2 0 01-2-2zM12 10v6M9 13h6',
  check: 'M5 12.5l4.5 4.5L19 7.5',
  select: circle(12, 12, 9) + 'M8 12.5l3 3 5-6',
  trash: 'M4 7h16M10 11v6M14 11v6M6 7l1 12a2 2 0 002 2h6a2 2 0 002-2l1-12M9 7V4h6v3',
  rename: 'M4 20h4L19 9l-4-4L4 16zM13 7l4 4',
  out: 'M15 4H7a2 2 0 00-2 2v12a2 2 0 002 2h8M10 12h11M17 8l4 4-4 4',
  more: circle(5, 12, 1.2) + circle(12, 12, 1.2) + circle(19, 12, 1.2),
  eraser: 'M15.5 4.5l4 4a1.5 1.5 0 010 2.1L11.6 18.5H7.4l-3-3a1.5 1.5 0 010-2.1l9-8.9a1.5 1.5 0 012.1 0zM9 9.5l5.5 5.5M11.6 18.5H20',
  duplicate: 'M9 9h10a1 1 0 011 1v10a1 1 0 01-1 1H9a1 1 0 01-1-1V10a1 1 0 011-1zM16 9V5a1 1 0 00-1-1H5a1 1 0 00-1 1v10a1 1 0 001 1h3M14 12v6M11 15h6',
  grid: 'M4 4h7v7H4zM13 4h7v7h-7zM4 13h7v7H4zM13 13h7v7h-7z',
  waterfall: 'M4 4h7v9H4zM13 4h7v5h-7zM4 15h7v5H4zM13 11h7v9h-7z',
  tray: 'M3 13.5L6 5h12l3 8.5V19a1 1 0 01-1 1H4a1 1 0 01-1-1zM3 13.5h5l1.5 2.5h5l1.5-2.5h5',
  close: 'M6 6l12 12M18 6L6 18',
  play: 'M8 5.5v13l10.5-6.5z',
  pause: 'M8.5 5.5v13M15.5 5.5v13',
  restart: 'M6 5.5v13M18 5.5v13L8.5 12z',
  replay: circle(12, 12, 9) + 'M10 8.5v7l5.5-3.5z',
};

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

  constructor(private gl: WebGL2RenderingContext) {
    this.scratch = typeof OffscreenCanvas !== 'undefined' ? new OffscreenCanvas(1, 1) : document.createElement('canvas');
    this.ctx = this.scratch.getContext('2d', { willReadFrequently: false })! as CanvasRenderingContext2D;
    this.measureCtx = document.createElement('canvas').getContext('2d')!;
  }

  beginFrame() {
    this.frame++;
  }

  private upload(source: TexImageSource, w: number, h: number, existing?: WebGLTexture): WebGLTexture {
    const gl = this.gl;
    const tex = existing ?? gl.createTexture()!;
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, tex);
    gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, true);
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, source);
    gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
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
    const ctx = this.measureCtx;
    ctx.font = fontOf(style);
    (ctx as CanvasRenderingContext2D & { letterSpacing?: string }).letterSpacing = `${style.spacing ?? 0}px`;
    const m = ctx.measureText(text);
    const ascent = m.fontBoundingBoxAscent ?? style.size * 0.88;
    const descent = m.fontBoundingBoxDescent ?? style.size * 0.24;
    return { width: m.width, ascent, descent };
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

  /** A white stroked icon `size` px square. */
  icon(name: string, size: number, weight = 2): Sprite {
    return this.get(
      `i|${name}|${size}|${weight}`,
      size,
      size,
      (ctx) => {
        const k = size / 24;
        ctx.scale(k, k);
        ctx.strokeStyle = '#fff';
        ctx.lineWidth = weight;
        ctx.lineCap = 'round';
        ctx.lineJoin = 'round';
        ctx.stroke(new Path2D(ICONS[name] ?? ''));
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
    const tex = this.upload(source, w, h);
    const sprite: Sprite = { id: this.nextID++, tex, w: w / this.dpr, h: h / this.dpr, pad: 0 };
    this.store(key, sprite, w * h * 4);
    return sprite;
  }

  has(key: string) {
    return this.entries.has(key);
  }

  /** Every sprite is drawn again at the new scale when next asked for. */
  clear() {
    for (const e of this.entries.values()) this.gl.deleteTexture(e.sprite.tex);
    this.entries.clear();
    this.bytes = 0;
  }
}
