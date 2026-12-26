// Port of RootView in apps/ios/Hanmo/App/HanmoApp.swift: the gallery, with the desk opened over
// it; the sheet flies between its thumbnail and its place on the desk. Everything is drawn into
// one WebGL canvas.
import { defaultGuide, findPaper, newArtwork, PAPER_SIZES, type Artwork, type InkRecording } from '@hanmo/core';
import { DeskScreen } from './desk/desk';
import { PlaybackScreen } from './desk/playback';
import { GalleryScreen, type Shade } from './gallery/gallery';
import { Compositor, type Rect } from './gfx/compositor';
import type { Sprite } from './gfx/sprites';
import { UI } from './gfx/ui';
import { inkstoneShaders, paperShaders, Program, sheetShaders } from '@hanmo/render';
import { noteActivity, setAway, whenIdle } from './activity';
import { frameMeter } from './perf';
import { EMBED, engagedWithApp, firstEngaged, pixelRatio, tellReady, tellScreen } from './embed';
import { onPrefsChange } from './prefs';
import { store } from './store';

interface Flight {
  kind: 'open' | 'close';
  work: Artwork;
  start: number;
  /** The screen as it was, fading out over the new one. */
  snap: { tex: WebGLTexture; id: number };
  /** The screen with the sheet still on it, to cut the flying sheet from (closing). */
  sheet?: { tex: WebGLTexture; id: number };
  from: Rect;
  /** What flies: a thumbnail, part of the snapshot, or a plain sheet of the paper's colour. */
  sprite: Sprite | null;
  uv: [number, number, number, number] | null;
  tint: [number, number, number];
  /** The shadow under the sheet where it set off. */
  shade: Shade;
  /** When the sheet reached the desk and the desk was ready. */
  landed: number;
}

/** `?slow` stretches the transitions tenfold, to look at them frame by frame. */
const SLOW = new URLSearchParams(location.search).has('slow') ? 10 : 1;
const FLY = 0.46 * SLOW;
const FADE = 0.3 * SLOW;
const ease = (t: number) => (t < 0.5 ? 4 * t * t * t : 1 - Math.pow(-2 * t + 2, 3) / 2);
const lerp = (a: number, b: number, t: number) => a + (b - a) * t;
const lerpRect = (a: Rect, b: Rect, t: number): Rect => ({ x: lerp(a.x, b.x, t), y: lerp(a.y, b.y, t), w: lerp(a.w, b.w, t), h: lerp(a.h, b.h, t) });

/** The paper shader's shadow round the sheet on the desk (see shaders/paper.ts), as a drop shadow. */
function deskShade(r: Rect): Shade {
  const lift = r.h * 0.006 + 3 / pixelRatio();
  return { dy: 0.3 * lift, blur: lift, a: 0.18, radius: 0 };
}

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
  /** 书写回放, over the desk or the gallery. */
  private playback: PlaybackScreen | null = null;
  private flight: Flight | null = null;
  private raf = 0;
  /** The library has been read (and the samples added). */
  private loaded = false;
  private meter = frameMeter();

  constructor(private canvas: HTMLCanvasElement) {
    this.gfx = new Compositor(canvas);
    this.ui = new UI(this.gfx);
    this.ui.onInvalidate = this.invalidate;
    this.gallery = new GalleryScreen({ invalidate: this.invalidate, open: (w, from) => this.open(w, from), replay: (w, r) => this.replay(w, r) });
    store.subscribe(this.invalidate);
    onPrefsChange(() => {
      this.gfx.redrawAll();
      this.invalidate();
    });
    this.listen();
    addEventListener('resize', this.invalidate);
    canvas.addEventListener('webglcontextlost', (e) => e.preventDefault());
    canvas.addEventListener('webglcontextrestored', () => location.reload());

    // `?desk` opens (or creates) a sheet straight away, `?demo` writes the reference strokes on an ephemeral sheet.
    const q = new URLSearchParams(location.search);
    void store.ready
      .then(() => {
        this.loaded = true;
        if (q.has('demo')) {
          const work = newArtwork('演示', 'sheng', PAPER_SIZES[1], { ...defaultGuide(), style: 'mi' });
          this.showDesk(work, true);
        } else if (q.has('desk')) {
          const work =
            store.works.find((w) => !store.incoming.has(w.id) && !store.preparing.has(w.id)) ??
            store.create('试笔', 'sheng', PAPER_SIZES[1], { ...defaultGuide(), style: 'mi' });
          this.showDesk(work);
        }
        this.invalidate();
        void this.warm();
      })
      .catch((e) => {
        console.warn('Library not loaded', e);
        this.loaded = true;
        this.invalidate();
      });
    this.invalidate();
  }

  /**
   * Builds the desk's shaders while the gallery is looked at, one at a time between frames, so
   * that opening the first sheet does not stop to build all of them as it flies in.
   */
  private async warm() {
    if (EMBED) await firstEngaged;
    const gl = this.gfx.gl;
    // The two a blank sheet is painted with come first: 铺纸 shows one as soon as it opens.
    for (const [vs, fs] of [...sheetShaders(), ...paperShaders(), ...inkstoneShaders()]) {
      await new Promise((resolve) => setTimeout(resolve, 40));
      await whenIdle();
      if (gl.isContextLost()) return;
      try {
        new Program(gl, vs, fs);
      } catch {
        // The desk says what is wrong when it is opened.
        return;
      }
    }
  }

  invalidate = () => {
    if (!this.raf) this.raf = requestAnimationFrame(this.frame);
  };

  // MARK: Frames

  private frame = (now: number) => {
    this.raf = 0;
    const began = performance.now();
    this.render(now / 1000);
    this.meter?.(now, performance.now() - began);
    // Background work stands back while something is being touched or is on the move, and stops
    // altogether while the desk or the playback is up, or a panel is open over the gallery (it
    // would take the frames of whatever is being dragged or scrolled in the panel).
    setAway(!!(this.desk || this.playback || this.gallery.occupied));
    if (this.ui.pointersDown || this.flight || (!this.desk && !this.playback && this.gallery.gliding)) noteActivity();
    if (EMBED) {
      if (this.loaded && this.shownComplete()) tellReady();
      tellScreen(this.playback ? 'playback' : this.desk ? 'desk' : 'gallery');
    }
    const desk = this.desk;
    if (this.ui.wantsFrame || this.flight || (desk && desk.active) || this.playback?.active) this.invalidate();
  };

  /** Whatever is on screen is fully drawn: the desk, or every card with its thumbnail. */
  private shownComplete() {
    if (this.flight || this.playback) return false;
    if (this.desk) return this.desk.loaded;
    return store.works.every((w) => this.gallery.thumbReady(w));
  }

  private render(t: number) {
    const ui = this.ui, gfx = this.gfx;
    const W = innerWidth, H = innerHeight;
    gfx.resize(W, H, pixelRatio());
    if (this.playback) {
      this.playback.step();
      ui.begin(t, W, H);
      this.playback.build(ui);
      ui.end();
      gfx.render(ui.ops);
      return;
    }
    this.desk?.step();
    ui.begin(t, W, H);
    this.land(t);
    if (this.desk) this.desk.build(ui);
    else this.gallery.build(ui);
    this.buildFlight(ui, t);
    ui.end();
    gfx.render(ui.ops);
  }

  /** Where it lands, the flying sheet waits for what it turns into (the paper on the desk, or the
   *  card's new thumbnail). Decided before the screens are built, so that what it turns into is
   *  drawn under it, shadow and all, in the very frame the flying sheet lets go of its own. */
  private land(t: number) {
    const f = this.flight;
    if (!f || f.landed || t - f.start < FLY) return;
    const ready =
      f.kind === 'open'
        ? (this.desk ? this.desk.loaded || !!this.desk.error : true) || t - f.start > FLY + 4
        : this.gallery.thumbReady(f.work) || t - f.start > FLY + 1.5;
    if (!ready) return;
    f.landed = t;
    if (f.kind === 'open' && this.desk) this.desk.showSheet = true;
    else this.gallery.hidden = null;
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

    // Once landed (see `land`), the sheet melts into what now lies under it.
    const opacity = f.landed ? 1 - Math.min(1, (t - f.landed) / ((f.kind === 'open' ? 0.22 : 0.16) * SLOW)) : 1;
    if (opacity <= 0) {
      this.flight = null;
      this.gallery.hidden = null;
      if (this.desk) this.desk.showSheet = true;
      ui.wantsFrame = true;
      return;
    }
    // The shadow turns from the one the sheet cast where it left into the one it casts where it
    // lands, lifting off the page in between. Once landed, the sheet below casts its own.
    const end = f.kind === 'open' ? deskShade(to) : this.gallery.restingShade();
    const lift = Math.sin(Math.PI * p);
    const radius = lerp(f.shade.radius, end.radius, p);
    if (!f.landed) {
      const sh = { dy: lerp(f.shade.dy, end.dy, p) + 10 * lift, blur: lerp(f.shade.blur, end.blur, p) + 14 * lift, a: lerp(f.shade.a, end.a, p) + 0.08 * lift };
      ui.rect('flight.shadow', r, radius, { fill: [0, 0, 0, 0], shadow: { dx: 0, dy: sh.dy, blur: sh.blur, color: [0, 0, 0, sh.a] } });
    }
    if (f.uv && f.sheet) ui.op({ kind: 'texture', key: 'flight.sheet', rect: r, tex: f.sheet.tex, texID: f.sheet.id, style: { uv: f.uv, opacity, radius } });
    else if (f.sprite) ui.spriteIn('flight.sheet', f.sprite, r, { opacity, radius });
    else ui.rect('flight.sheet', r, radius, { fill: [...f.tint, 1], opacity });
    ui.wantsFrame = true;
  }

  // MARK: Moving between the gallery and the desk

  /** Plays back how a work was written, over whatever is showing. */
  private replay(work: Artwork, recording: InkRecording) {
    if (this.playback || this.flight) return;
    this.ui.blur();
    this.playback = new PlaybackScreen(this.gfx, work, recording, {
      invalidate: this.invalidate,
      close: () => {
        this.playback?.dispose();
        this.playback = null;
        this.ui.blur();
        this.gfx.redrawAll();
        this.invalidate();
      },
    });
    this.gfx.redrawAll();
    this.invalidate();
  }

  private showDesk(work: Artwork, ephemeral = false) {
    const desk = new DeskScreen(this.gfx, work, { invalidate: this.invalidate, close: (w) => this.close(w), replay: (w, r) => this.replay(w, r) }, ephemeral);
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
    const shade = this.gallery.thumbShades.get(work.id) ?? this.gallery.restingShade();
    this.render(performance.now() / 1000);
    const snap = this.gfx.snapshot();
    const t = findPaper(work.paperID).tint;
    this.showDesk(work);
    this.desk!.showSheet = false;
    this.flight = { kind: 'open', work, start: performance.now() / 1000, snap, from: from ?? centreRect(work, 0.2, W, H), sprite, uv: null, tint: [t.r, t.g, t.b], shade, landed: 0 };
    this.invalidate();
  }

  private close(work: Artwork) {
    const desk = this.desk;
    if (!desk || this.flight) return;
    const W = innerWidth, H = innerHeight;
    if (desk.paper.zoomed) desk.paper.resetZoom();
    // The desk as it is now, to cut the sheet out of and fly it back; then the desk without the
    // sheet (or its shadow) to fade away, so the sheet is not left behind on it.
    desk.hideChrome = true;
    this.render(performance.now() / 1000);
    const sheet = this.gfx.snapshot(1);
    desk.hideChrome = false;
    desk.showSheet = false;
    this.render(performance.now() / 1000);
    const snap = this.gfx.snapshot();
    const raw = desk.paper.ready ? desk.paper.sheetRect : centreRect(work, 0.7, W, H);
    const x0 = Math.max(0, Math.min(W, raw.x)), y0 = Math.max(0, Math.min(H, raw.y));
    const x1 = Math.max(x0, Math.min(W, raw.x + raw.w)), y1 = Math.max(y0, Math.min(H, raw.y + raw.h));
    const from = x1 > x0 && y1 > y0 ? { x: x0, y: y0, w: x1 - x0, h: y1 - y0 } : centreRect(work, 0.7, W, H);
    const uv: [number, number, number, number] = [from.x / W, 1 - from.y / H, (from.x + from.w) / W, 1 - (from.y + from.h) / H];
    desk.dispose();
    this.desk = null;
    this.ui.blur();
    this.gfx.redrawAll();
    const t = findPaper(work.paperID).tint;
    this.gallery.hidden = work.id;
    this.flight = { kind: 'close', work, start: performance.now() / 1000, snap, sheet, from, sprite: null, uv, tint: [t.r, t.g, t.b], shade: deskShade(from), landed: 0 };
    this.invalidate();
  }

  // MARK: Input

  private listen() {
    const c = this.canvas, ui = this.ui;
    const blocked = () => !!this.flight;
    c.addEventListener('pointerdown', (e) => {
      if (blocked()) return;
      c.setPointerCapture(e.pointerId);
      noteActivity();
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
    // However a press ends, it ends, and never stays held: let go off the canvas or the window (the
    // up may then land elsewhere, or not at all), the capture lost, the window left.
    const upElsewhere = (e: PointerEvent) => {
      if (e.target === c || !ui.holds(e.pointerId)) return;
      ui.pointerUp(e, e.type === 'pointercancel');
      this.invalidate();
    };
    addEventListener('pointerup', upElsewhere, true);
    addEventListener('pointercancel', upElsewhere, true);
    // After a normal up the press is already over; otherwise the up never came.
    c.addEventListener('lostpointercapture', (e) => {
      if (!ui.holds(e.pointerId)) return;
      ui.pointerUp(e, true);
      this.invalidate();
    });
    const drop = () => {
      if (!ui.pointersDown) return;
      ui.cancelAll();
      this.invalidate();
    };
    addEventListener('blur', drop);
    document.addEventListener('visibilitychange', () => document.hidden && drop());
    c.addEventListener(
      'wheel',
      (e) => {
        // Embedded and not yet tapped into, the wheel scrolls the page around it.
        if (!engagedWithApp()) return;
        e.preventDefault();
        noteActivity();
        if (!blocked()) ui.wheel(e);
      },
      { passive: false },
    );
    c.addEventListener('contextmenu', (e) => e.preventDefault());
    addEventListener('keydown', (e) => {
      if (ui.focus) return;
      if (this.playback) {
        if (e.key === 'Escape') this.playback.escape();
        else if (e.key === ' ') {
          e.preventDefault();
          this.playback.togglePlaying();
        }
        this.invalidate();
        return;
      }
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
