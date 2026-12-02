// Port of RootView in apps/ios/Hanmo/App/HanmoApp.swift: the gallery, with the desk opened over
// it; the sheet flies between its thumbnail and its place on the desk. Everything is drawn into
// one WebGL canvas.
import { defaultGuide, findPaper, PAPER_SIZES, type Artwork } from '@hanmo/core';
import { DeskScreen } from './desk/desk';
import { GalleryScreen } from './gallery/gallery';
import { Compositor, type Rect } from './gfx/compositor';
import type { Sprite } from './gfx/sprites';
import { UI } from './gfx/ui';
import { onPrefsChange } from './prefs';
import { store } from './store';

interface Flight {
  kind: 'open' | 'close';
  work: Artwork;
  start: number;
  /** The screen as it was, fading out over the new one. */
  snap: { tex: WebGLTexture; id: number };
  from: Rect;
  /** What flies: a thumbnail, part of the snapshot, or a plain sheet of the paper's colour. */
  sprite: Sprite | null;
  uv: [number, number, number, number] | null;
  tint: [number, number, number];
  /** When the sheet reached the desk and the desk was ready. */
  landed: number;
}

const FLY = 0.46;
const FADE = 0.3;
const ease = (t: number) => (t < 0.5 ? 4 * t * t * t : 1 - Math.pow(-2 * t + 2, 3) / 2);
const lerp = (a: number, b: number, t: number) => a + (b - a) * t;
const lerpRect = (a: Rect, b: Rect, t: number): Rect => ({ x: lerp(a.x, b.x, t), y: lerp(a.y, b.y, t), w: lerp(a.w, b.w, t), h: lerp(a.h, b.h, t) });

function centreRect(work: Artwork, fraction: number, W: number, H: number): Rect {
  const aspect = work.widthCM / work.heightCM;
  const w = Math.min(W, H) * fraction;
  return { x: W / 2 - w / 2, y: H / 2 - w / aspect / 2, w, h: w / aspect };
}

export class App {
  readonly gfx: Compositor;
  readonly ui: UI;
  private gallery: GalleryScreen;
  private desk: DeskScreen | null = null;
  private flight: Flight | null = null;
  private raf = 0;

  constructor(private canvas: HTMLCanvasElement) {
    this.gfx = new Compositor(canvas);
    this.ui = new UI(this.gfx);
    this.ui.onInvalidate = this.invalidate;
    this.gallery = new GalleryScreen({ invalidate: this.invalidate, open: (w, from) => this.open(w, from) });
    store.subscribe(this.invalidate);
    onPrefsChange(() => {
      this.gfx.redrawAll();
      this.invalidate();
    });
    this.listen();
    addEventListener('resize', this.invalidate);
    canvas.addEventListener('webglcontextlost', (e) => e.preventDefault());
    canvas.addEventListener('webglcontextrestored', () => location.reload());

    // `?desk` opens (or creates) a sheet straight away, `?demo` also writes the reference strokes.
    const q = new URLSearchParams(location.search);
    void store.ready.then(() => {
      if (q.has('desk') || q.has('demo')) {
        const work = store.works[0] ?? store.create('试笔', 'sheng', PAPER_SIZES[1], { ...defaultGuide(), style: 'mi' });
        this.showDesk(work);
      }
      this.invalidate();
    });
    this.invalidate();
  }

  invalidate = () => {
    if (!this.raf) this.raf = requestAnimationFrame(this.frame);
  };

  // MARK: Frames

  private frame = (now: number) => {
    this.raf = 0;
    this.render(now / 1000);
    const desk = this.desk;
    if (this.ui.wantsFrame || this.flight || (desk && desk.active)) this.invalidate();
  };

  private render(t: number) {
    const ui = this.ui, gfx = this.gfx;
    const W = innerWidth, H = innerHeight;
    gfx.resize(W, H, Math.min(2, devicePixelRatio || 1));
    this.desk?.step();
    ui.begin(t, W, H);
    if (this.desk) this.desk.build(ui);
    else this.gallery.build(ui);
    this.buildFlight(ui, t);
    ui.end();
    gfx.render(ui.ops);
  }

  private buildFlight(ui: UI, t: number) {
    const f = this.flight;
    if (!f) return;
    const W = ui.width, H = ui.height;
    const age = t - f.start;
    // The old screen fades away.
    const fade = 1 - Math.min(1, age / FADE);
    if (fade > 0) ui.op({ kind: 'texture', key: 'flight.snap', rect: { x: 0, y: 0, w: W, h: H }, tex: f.snap.tex, texID: f.snap.id, style: { uv: [0, 1, 1, 0], opacity: ease(fade) } });

    let to: Rect | null;
    if (f.kind === 'open') to = this.desk ? this.desk.sheetRect(W, H) : null;
    else to = this.gallery.thumbRects.get(f.work.id) ?? null;
    to ??= centreRect(f.work, f.kind === 'open' ? 0.7 : 0.2, W, H);
    const p = ease(Math.min(1, age / FLY));
    const r = lerpRect(f.from, to, p);

    // At the desk, the sheet waits for the paper and then melts into it.
    let opacity = 1;
    if (age >= FLY) {
      const ready = f.kind === 'close' || (this.desk?.loaded ?? true);
      if (ready && !f.landed) f.landed = t;
      if (f.landed) opacity = 1 - Math.min(1, (t - f.landed) / (f.kind === 'open' ? 0.22 : 0.08));
    }
    if (opacity <= 0) {
      this.flight = null;
      this.gallery.hidden = null;
      ui.wantsFrame = true;
      return;
    }
    const lift = Math.sin(Math.PI * p);
    ui.rect('flight.shadow', r, 4, { fill: [0, 0, 0, 0], opacity, shadow: { dx: 0, dy: 4 + 12 * lift, blur: 6 + 18 * lift, color: [0, 0, 0, 0.28] } });
    if (f.uv) ui.op({ kind: 'texture', key: 'flight.sheet', rect: r, tex: f.snap.tex, texID: f.snap.id, style: { uv: f.uv, opacity, radius: 3 } });
    else if (f.sprite) ui.spriteIn('flight.sheet', f.sprite, r, { opacity, radius: 3 });
    else ui.rect('flight.sheet', r, 3, { fill: [...f.tint, 1], opacity });
    ui.wantsFrame = true;
  }

  // MARK: Moving between the gallery and the desk

  private showDesk(work: Artwork) {
    const desk = new DeskScreen(this.gfx, work, { invalidate: this.invalidate, close: (w) => this.close(w) });
    this.desk = desk;
    this.ui.blur();
    void desk.load().catch((e) => {
      desk.error = String(e?.message ?? e);
      this.invalidate();
    });
    this.invalidate();
  }

  private open(work: Artwork, from: Rect | null) {
    if (this.desk || this.flight) return;
    const ui = this.ui;
    const W = innerWidth, H = innerHeight;
    // Draw the gallery once more without the card, and keep that picture to fade out.
    this.gallery.hidden = work.id;
    const sprite = this.gallery.thumbSprite(ui, work);
    this.render(performance.now() / 1000);
    const snap = this.gfx.snapshot();
    const t = findPaper(work.paperID).tint;
    this.showDesk(work);
    this.flight = { kind: 'open', work, start: performance.now() / 1000, snap, from: from ?? centreRect(work, 0.2, W, H), sprite, uv: null, tint: [t.r, t.g, t.b], landed: 0 };
    this.invalidate();
  }

  private close(work: Artwork) {
    const desk = this.desk;
    if (!desk || this.flight) return;
    const W = innerWidth, H = innerHeight;
    // The desk as it is now, with the sheet cut out of it to fly back.
    this.render(performance.now() / 1000);
    const snap = this.gfx.snapshot();
    const from = desk.paper.ready ? desk.paper.sheetRect : centreRect(work, 0.7, W, H);
    const uv: [number, number, number, number] = [from.x / W, 1 - from.y / H, (from.x + from.w) / W, 1 - (from.y + from.h) / H];
    desk.dispose();
    this.desk = null;
    this.ui.blur();
    this.gfx.redrawAll();
    const t = findPaper(work.paperID).tint;
    this.gallery.hidden = work.id;
    this.flight = { kind: 'close', work, start: performance.now() / 1000, snap, from, sprite: null, uv, tint: [t.r, t.g, t.b], landed: 0 };
    this.invalidate();
  }

  // MARK: Input

  private listen() {
    const c = this.canvas, ui = this.ui;
    const blocked = () => !!this.flight;
    c.addEventListener('pointerdown', (e) => {
      if (blocked()) return;
      c.setPointerCapture(e.pointerId);
      ui.pointerDown(e);
      this.invalidate();
    });
    c.addEventListener('pointermove', (e) => {
      if (blocked()) return;
      ui.pointerMove(e);
    });
    c.addEventListener('pointerup', (e) => {
      ui.pointerUp(e);
      this.invalidate();
    });
    c.addEventListener('pointercancel', (e) => {
      ui.pointerUp(e, true);
      this.invalidate();
    });
    c.addEventListener('pointerleave', (e) => ui.pointerLeave(e));
    c.addEventListener(
      'wheel',
      (e) => {
        e.preventDefault();
        if (!blocked()) ui.wheel(e);
      },
      { passive: false },
    );
    c.addEventListener('contextmenu', (e) => e.preventDefault());
    addEventListener('keydown', (e) => {
      if (ui.focus) return;
      const mod = e.metaKey || e.ctrlKey;
      if (mod && e.key.toLowerCase() === 'z' && this.desk) {
        e.preventDefault();
        if (e.shiftKey) this.desk.redo();
        else this.desk.undo();
        this.invalidate();
      } else if (mod && e.key.toLowerCase() === 'y' && this.desk) {
        e.preventDefault();
        this.desk.redo();
        this.invalidate();
      } else if (e.key === 'Escape') {
        if (this.desk) this.desk.escape();
        else this.gallery.escape();
        this.invalidate();
      }
    });
  }
}
