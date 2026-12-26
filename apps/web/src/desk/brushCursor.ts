// The brush in the hand, drawn where a mouse points on the sheet: the head of the chosen brush,
// tip up and to the left like a pointer, its tip on the point it writes at. It shows the hair of
// the brush, how much ink it holds and the ink's colour.
//
// It is held above the paper: its shadow falls away from it, further for the parts higher up.
// Pressed onto the paper the shadow closes in under the tip, and the hairs give, just as the
// stroke engine lays them: the brush comes down where the line is being drawn (the engine's
// root, which runs a little behind the hand), the hairs splay and shorten with the pressure, and
// the harder it is pressed the more of the tuft lies flat on the paper, back along the line the
// way the engine's tip trails, so the drawn tip lies on the ink it leaves.
// Pushed into a bowl the brush goes in under the surface and bends the same way, dragged through
// the ink behind the hand, its hairs opening a little as they drink; out of the liquid they
// gather to a point again.
// A pen draws with its own tip, so it gets none of this.
//
// It is a small canvas of its own over the page rather than a CSS cursor: CSS cursors are capped
// at 128 px, are slow to change as the ink runs down, and place their hot spot differently from
// browser to browser.
import type { BrushKind } from '@hanmo/core';
import { brushMetrics, drawBrushHead } from './brushHead';

/** How the brush leans: from the tip, down and to the right, so the tip points up-left. */
const ANGLE = (58 * Math.PI) / 180;
const COS = Math.cos(ANGLE), SIN = Math.sin(ANGLE);
/** Which way the brush runs from its tip up to the hand, on the page. */
export const BRUSH_LEAN: readonly [number, number] = [COS, SIN];
/** Longest the head may be drawn, tip to the end of the handle shown, CSS px. */
const MAX_LENGTH = 300;
/** Size of the head when the sheet's scale is not known, as on the brush rest. */
const PLAIN_SCALE = 0.82;
/**
 * Which way shadows fall on the page: down and a little to the left, away from the light that
 * catches the upper side of the brush, and across the brush rather than along it.
 */
const LIGHT: [number, number] = [-0.35, 0.94];

export interface BrushCursorLook {
  kind: BrushKind;
  ink: [number, number, number];
  load: number;
  /**
   * The widest stroke the brush lays, CSS px on the sheet as it lies: the head is drawn to the
   * same scale, so what it presses out matches the ink. 0 when not known.
   */
  maxWidth: number;
}

/** As PaperScene.brushPose: pressure 0–1, and the root and tip of the hairs in the page, CSS px. */
export interface BrushPose {
  press: number;
  root: { x: number; y: number };
  tip: { x: number; y: number };
  /** Width of the footprint at the root. */
  width: number;
}

interface State {
  /** 1 held above the paper, 0 with the tip on it. */
  height: number;
  press: number;
  /** Where the tip lies from the root, CSS px in the brush's own frame (x along it towards the handle). */
  trailX: number;
  trailY: number;
  /** Width the hairs are pressed out to at the root, CSS px; 0 off the sheet. */
  width: number;
  /** 0 gathered to a point, 1 opened out drinking ink in a bowl. */
  spread: number;
  /** 0 in the air, 1 pushed down under the surface of a bowl. */
  under: number;
}

/** The head drawn flat, tip to the left, with room round it for the hairs to bend into. */
interface Head {
  key: string;
  shapeKey: string;
  canvas: HTMLCanvasElement;
  w: number;
  h: number;
  /** The tip, and the length of the tuft. */
  tipX: number;
  cy: number;
  tuft: number;
  /** Across the tuft at its fullest, CSS px. */
  diameter: number;
  softness: number;
  /** How wide the head is drawn at each column of `canvas`, device px. */
  profile: Float32Array;
}

export class BrushCursor {
  private canvas = document.createElement('canvas');
  private ctx = this.canvas.getContext('2d')!;
  /** The head bent into its pose, and its shadow. */
  private bent = document.createElement('canvas');
  private shade = document.createElement('canvas');
  /** Room in `bent` round the head, CSS px. */
  private margin = { x: 0, y: 0 };
  private head: Head | null = null;
  private profiles = new Map<string, Float32Array>();
  /** Where the tip lies in the canvas, CSS px. */
  private hot = { x: 0, y: 0 };
  private size = { w: 0, h: 0 };
  private shown = false;
  private look: BrushCursorLook | null = null;
  private at = { x: 0, y: 0 };
  private now: State = { height: 1, press: 0, trailX: 0, trailY: 0, width: 0, spread: 0, under: 0 };
  private target: State = { height: 1, press: 0, trailX: 0, trailY: 0, width: 0, spread: 0, under: 0 };
  /** The stroke engine has the brush on the paper. */
  private writing = false;
  /** The brush is pushed into a bowl; its tip, dragged through the ink behind it, in the page. */
  private soaking: { tip: { x: number; y: number }; press: number } | null = null;
  /** The bowl it was last pushed into holds clear water. */
  private water = false;
  /** How far up the brush from the tip the surface may lie and still be over the liquid, CSS px. */
  private room = Infinity;
  private drawn = '';
  private raf = 0;
  private lastT = 0;

  constructor(private dpr = devicePixelRatio || 1) {
    const s = this.canvas.style;
    s.position = 'fixed';
    s.left = '0';
    s.top = '0';
    s.pointerEvents = 'none';
    s.zIndex = '10';
    s.display = 'none';
    s.willChange = 'transform';
    document.body.appendChild(this.canvas);
    addEventListener('pointerout', this.onOut);
    addEventListener('blur', this.hide);
  }

  dispose() {
    cancelAnimationFrame(this.raf);
    removeEventListener('pointerout', this.onOut);
    removeEventListener('blur', this.hide);
    this.canvas.remove();
  }

  /** Leaving the window takes the brush away. */
  private onOut = (e: PointerEvent) => {
    if (!e.relatedTarget) this.hide();
  };

  setDpr(dpr: number) {
    if (dpr === this.dpr || !(dpr > 0)) return;
    this.dpr = dpr;
    this.head = null;
    this.profiles.clear();
    this.drawn = '';
    if (this.shown) this.redraw();
  }

  /** What brush is in the hand, and how it is loaded. Cheap to call every frame. */
  setLook(look: BrushCursorLook) {
    this.look = look;
    if (this.shown) this.redraw();
  }

  /**
   * How the brush lies on the paper, null while it is off it. While on it, the brush is drawn at
   * the engine's root rather than under the pointer. Cheap to call every frame.
   */
  setPose(pose: BrushPose | null) {
    const t = this.target;
    if (!pose) {
      // Off the sheet the hairs spring back; what presses them in a bowl is up to show().
      if (this.writing) {
        this.writing = false;
        t.press = 0;
        t.trailX = t.trailY = t.width = 0;
        this.animate();
      }
      return;
    }
    this.writing = true;
    const head = this.head;
    t.height = 0;
    t.press = Math.min(1, Math.max(0, pose.press));
    let vx = pose.tip.x - pose.root.x, vy = pose.tip.y - pose.root.y;
    if (head) {
      // No more hair can lie on the paper than the tuft has.
      const l = Math.hypot(vx, vy), most = head.tuft * 0.7;
      if (l > most) (vx *= most / l), (vy *= most / l);
    }
    // Into the brush's frame.
    t.trailX = vx * COS + vy * SIN;
    t.trailY = -vx * SIN + vy * COS;
    t.width = Math.max(0, pose.width);
    // The engine has already smoothed these: follow them exactly, so the tip stays on the ink.
    this.now.width = t.width;
    this.now.press = t.press;
    this.now.trailX = t.trailX;
    this.now.trailY = t.trailY;
    this.at = { ...pose.root };
    if (this.shown) {
      this.redraw();
      this.place();
    }
    this.animate();
  }

  /**
   * The pointer at (x, y) in the page, CSS px; `pressed` while it holds the brush down, `press`
   * hard (on the sheet the stroke engine says instead).
   */
  show(x: number, y: number, pressed: boolean, press = 0) {
    // While the engine (or a bowl) has the brush down, it says where it is and how hard it presses.
    if (!this.writing && !this.soaking) {
      this.at = { x, y };
      this.target.press = pressed ? press : 0;
    }
    this.target.height = pressed ? 0 : 1;
    if (!this.look) return;
    if (!this.shown) {
      this.shown = true;
      this.canvas.style.display = 'block';
      // Coming back into view, the brush is where it should be at once.
      this.now = { ...this.target };
    }
    this.redraw();
    this.place();
    this.animate();
  }

  /**
   * The brush pushed into a bowl at (x, y) in the page, `press` hard, or lifted out of it (null).
   * Call it as the pointer moves; the hairs go on moving between calls.
   */
  soak(at: { x: number; y: number } | null, press = 0.6, where: { water: boolean; under: number; room?: number } = { water: false, under: 1 }) {
    const t = this.target;
    if (!at) {
      if (this.soaking) {
        this.soaking = null;
        t.press = 0;
        t.trailX = t.trailY = t.width = t.spread = t.under = 0;
        this.animate();
      }
      return;
    }
    if (!this.soaking) this.soaking = { tip: { ...at }, press };
    this.soaking.press = press;
    this.at = { ...at };
    t.height = 0;
    // Only under the surface do the hairs drink and open; on the wall they are just pressed.
    // How far under goes from 0 at the edge of the liquid to 1 well inside it.
    this.water = where.water;
    this.room = where.room ?? Infinity;
    t.under = Math.min(1, Math.max(0, where.under));
    t.spread = t.under;
    this.stepSoak(0);
    if (this.shown) {
      this.redraw();
      this.place();
    }
    this.animate();
  }

  /** Drags the tip through the ink behind the hand, on a leash as long as the hairs allow. */
  private stepSoak(dt: number) {
    const s = this.soaking, head = this.head;
    if (!s || !head) return;
    const k = 1 - Math.exp(-dt / 0.12);
    s.tip.x += (this.at.x - s.tip.x) * k;
    s.tip.y += (this.at.y - s.tip.y) * k;
    let vx = s.tip.x - this.at.x, vy = s.tip.y - this.at.y;
    const l = Math.hypot(vx, vy), leash = head.tuft * 0.42;
    if (l > leash) {
      vx *= leash / l;
      vy *= leash / l;
      s.tip.x = this.at.x + vx;
      s.tip.y = this.at.y + vy;
    }
    // Pushed down onto the floor of the bowl, the hairs fold over and lie on along the brush.
    const fold = head.tuft * 0.24 * s.press;
    vx -= COS * fold;
    vy -= SIN * fold;
    const t = this.target;
    t.press = s.press;
    t.trailX = vx * COS + vy * SIN;
    t.trailY = -vx * SIN + vy * COS;
    // Only in the liquid do the hairs open out; pressed on the wall they keep together.
    t.width = head.diameter * (1 + 0.3 * head.softness) * t.under;
  }

  hide = () => {
    this.soaking = null;
    if (!this.shown) return;
    this.shown = false;
    this.canvas.style.display = 'none';
    cancelAnimationFrame(this.raf);
    this.raf = 0;
  };

  private place() {
    this.canvas.style.transform = `translate(${this.at.x - this.hot.x}px, ${this.at.y - this.hot.y}px)`;
  }

  /** Eases the brush towards its pose: the hairs and the hand have a little weight. */
  private animate() {
    if (this.raf || !this.shown) return;
    this.lastT = performance.now();
    const frame = (t: number) => {
      this.raf = 0;
      const dt = Math.min(0.05, (t - this.lastT) / 1000);
      this.lastT = t;
      const n = this.now, g = this.target;
      const ease = (tau: number) => 1 - Math.exp(-dt / tau);
      // Coming down onto the paper is quick; lifting off a touch slower.
      n.height += (g.height - n.height) * ease(g.height < n.height ? 0.045 : 0.09);
      n.press += (g.press - n.press) * ease(0.04);
      // Lifted off, the hairs spring back.
      const k = ease(0.06);
      n.trailX += (g.trailX - n.trailX) * k;
      n.trailY += (g.trailY - n.trailY) * k;
      n.width += (g.width - n.width) * k;
      // The hairs open slowly as they drink, and gather as soon as they leave the liquid.
      n.spread += (g.spread - n.spread) * ease(g.spread > n.spread ? 0.35 : 0.06);
      // The brush sinks in bit by bit, and comes out a little quicker.
      n.under += (g.under - n.under) * ease(g.under > n.under ? 0.35 : 0.15);
      if (this.soaking) this.stepSoak(dt);
      const still =
        !this.soaking &&
        Math.abs(g.height - n.height) < 0.004 &&
        Math.abs(g.press - n.press) < 0.004 &&
        Math.hypot(g.trailX - n.trailX, g.trailY - n.trailY) < 0.05 &&
        Math.abs(g.width - n.width) < 0.05 &&
        Math.abs(g.spread - n.spread) < 0.004 &&
        Math.abs(g.under - n.under) < 0.004;
      if (still) this.now = { ...g };
      this.redraw();
      if (!still && this.shown) this.raf = requestAnimationFrame(frame);
    };
    this.raf = requestAnimationFrame(frame);
  }

  // MARK: Drawing

  private headFor(look: BrushCursorLook): Head {
    // Ink runs down in small steps: the head is drawn again only when it would look different.
    const load = Math.round(Math.min(1, look.load) * 40) / 40;
    const kind = look.kind;
    // To the sheet's scale: a round tuft pressed fully down spreads a little wider than it is.
    // Kept within bounds, so a far zoom does not give a tiny or a huge brush.
    let scale = look.maxWidth > 0 ? (0.85 * look.maxWidth) / brushMetrics(kind, 1).diameter : PLAIN_SCALE;
    scale = Math.round(Math.min(3.2, Math.max(0.4, scale)) * 50) / 50;
    const full = (s: number) => {
      const m = brushMetrics(kind, s);
      // A good length of the handle shows: past its first node and into the inscription.
      return { m, length: 1.5 + m.length + m.ferrule + 72 * s };
    };
    const natural = full(scale).length;
    if (natural > MAX_LENGTH) scale *= MAX_LENGTH / natural;
    const dpr = this.dpr;
    const shapeKey = `${kind.id}|${scale.toFixed(4)}|${dpr}`;
    const key = `${shapeKey}|${look.ink.map((v) => v.toFixed(3)).join(',')}|${load}`;
    if (this.head?.key === key) return this.head;
    const { m, length } = full(scale);
    const w = Math.ceil(length), h = Math.ceil(m.diameter + 6);
    const cw = Math.ceil(w * dpr), ch = Math.ceil(h * dpr);
    const sameShape = this.head?.shapeKey === shapeKey;
    const canvas = this.head?.canvas ?? document.createElement('canvas');
    if (canvas.width !== cw || canvas.height !== ch) {
      canvas.width = cw;
      canvas.height = ch;
    }
    const c = canvas.getContext('2d')!;
    c.setTransform(1, 0, 0, 1, 0, 0);
    c.clearRect(0, 0, cw, ch);
    c.setTransform(dpr, 0, 0, dpr, 0, 0);
    drawBrushHead(c, kind, w, h, { ink: look.ink, load, scale });
    // The silhouette of the tuft depends only on kind, scale and dpr — never on ink colour or load —
    // so the column profile is measured once per shape rather than via getImageData mid-stroke.
    let profile = this.profiles.get(shapeKey);
    if (!profile) {
      const px = c.getImageData(0, 0, cw, ch).data;
      profile = new Float32Array(cw);
      for (let x = 0; x < cw; x++) {
        let n = 0;
        for (let y = 0; y < ch; y++) n += px[(y * cw + x) * 4 + 3] / 255;
        profile[x] = n;
      }
      if (this.profiles.size > 32) this.profiles.clear();
      this.profiles.set(shapeKey, profile);
    }
    // The handle goes on out of sight up the hand: let it fade rather than stop.
    const handleFrom = 1.5 + m.length + m.ferrule;
    const fade = c.createLinearGradient(handleFrom + 36 * scale, 0, w, 0);
    fade.addColorStop(0, 'rgb(0 0 0 / 0)');
    fade.addColorStop(1, 'rgb(0 0 0 / 1)');
    c.globalCompositeOperation = 'destination-out';
    c.fillStyle = fade;
    c.fillRect(handleFrom, 0, w - handleFrom, h);
    c.globalCompositeOperation = 'source-over';
    this.head = { key, shapeKey, canvas, w, h, tipX: 1.5, cy: h / 2, tuft: m.length, diameter: m.diameter, softness: kind.softness, profile };
    if (!sameShape) this.layOut(this.head);
    else this.drawn = '';
    return this.head;
  }

  /** Sizes the canvases for a head: room for the hairs to bend and the farthest shadow. */
  private layOut(head: Head) {
    const dpr = this.dpr;
    // The tip can lie up to 0.7 of the tuft from the root, every way.
    this.margin = { x: Math.ceil(head.tuft * 0.75) + 4, y: Math.ceil(head.tuft * 0.75 + head.h * 0.5) };
    const bw = head.w + this.margin.x, bh = head.h + this.margin.y * 2;
    for (const c of [this.bent, this.shade]) {
      c.width = Math.ceil(bw * dpr);
      c.height = Math.ceil(bh * dpr);
    }
    // Everything the canvas has to hold, in the frame with the tip at the origin: the head turned
    // to lean, at its biggest, and its shadow when held highest.
    const tx = this.margin.x + head.tipX, ty = this.margin.y + head.cy;
    const pts: [number, number][] = [];
    for (const [x, y] of [
      [0, 0],
      [bw, 0],
      [0, bh],
      [bw, bh],
    ]) {
      const lx = (x - tx) * 1.05, ly = (y - ty) * 1.05;
      const p: [number, number] = [lx * COS - ly * SIN, lx * SIN + ly * COS];
      pts.push(p);
      const z = this.shadowHeight(1, 0, lx);
      pts.push([p[0] + LIGHT[0] * z, p[1] + LIGHT[1] * z]);
    }
    const pad = 10;
    const minX = Math.min(...pts.map((p) => p[0])) - pad, maxX = Math.max(...pts.map((p) => p[0])) + pad;
    const minY = Math.min(...pts.map((p) => p[1])) - pad, maxY = Math.max(...pts.map((p) => p[1])) + pad;
    this.hot = { x: Math.round(-minX), y: Math.round(-minY) };
    this.size = { w: Math.ceil(maxX - minX), h: Math.ceil(maxY - minY) };
    const c = this.canvas;
    c.width = Math.ceil(this.size.w * dpr);
    c.height = Math.ceil(this.size.h * dpr);
    c.style.width = `${this.size.w}px`;
    c.style.height = `${this.size.h}px`;
    this.drawn = '';
  }

  /**
   * How far above the paper a point of the brush is, `along` CSS px up it from the tip: the tip
   * hovers a little, and the brush rises steeply towards the hand.
   */
  private shadowHeight(height: number, press: number, along: number) {
    return 0.4 + 8.5 * height + Math.max(0, along) * (0.14 + 0.09 * height - 0.03 * press);
  }

  private redraw() {
    if (!this.look) return;
    const head = this.headFor(this.look);
    const n = this.now;
    const q = (v: number) => Math.round(v * 200) / 200;
    const key = `${head.key}|${q(n.height)}|${q(n.press)}|${q(n.trailX / 10)}|${q(n.trailY / 10)}|${q(n.width / 10)}|${q(n.spread)}|${q(n.under)}`;
    if (key === this.drawn) return;
    this.drawn = key;
    this.bend(head, n);

    const dpr = this.dpr;
    const ctx = this.ctx;
    ctx.setTransform(1, 0, 0, 1, 0, 0);
    ctx.clearRect(0, 0, this.canvas.width, this.canvas.height);
    // The frame of the bent head, turned to lean, the tip on the hot spot. Held higher, it is
    // nearer the eye and looks a shade bigger.
    const s = 1 + 0.04 * n.height;
    const tx = this.margin.x + head.tipX, ty = this.margin.y + head.cy;
    const base = () => {
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      ctx.translate(this.hot.x, this.hot.y);
      ctx.rotate(ANGLE);
      ctx.scale(s, s);
    };
    const bw = this.bent.width / dpr, bh = this.bent.height / dpr;

    // The shadow: each point of the brush is thrown along the light by its height above the
    // paper. Height grows along the brush, so in the brush's frame the throw is an affine map.
    const lx = LIGHT[0] * COS + LIGHT[1] * SIN, ly = -LIGHT[0] * SIN + LIGHT[1] * COS;
    const z0 = this.shadowHeight(n.height, n.press, 0) / s;
    const k = this.shadowHeight(n.height, n.press, 1) - this.shadowHeight(n.height, n.press, 0);
    base();
    ctx.transform(1 + lx * k, ly * k, 0, 1, lx * z0, ly * z0);
    // Filter lengths are in canvas pixels, untouched by the transform.
    ctx.filter = `blur(${(0.9 + 3.2 * n.height) * dpr}px)`;
    ctx.globalAlpha = 0.34 - 0.1 * n.height;
    ctx.drawImage(this.shade, -tx, -ty, bw, bh);
    ctx.filter = 'none';
    ctx.globalAlpha = 1;

    base();
    ctx.drawImage(this.bent, -tx, -ty, bw, bh);
    if (this.shown) this.place();
  }

  /**
   * Draws the head into `bent` with its hairs given to the pose, column by column from the
   * ferrule to the tip. The tuft runs from the ferrule down to the root, shortened as the brush
   * is pressed down, then the hairs on the paper turn and lie along the trail to the tip. The
   * hairs splay with the pressure.
   */
  private bend(head: Head, n: State) {
    const dpr = this.dpr;
    const c = this.bent.getContext('2d')!;
    c.setTransform(1, 0, 0, 1, 0, 0);
    c.clearRect(0, 0, this.bent.width, this.bent.height);
    const src = head.canvas;
    const H = src.height;
    const tipX = head.tipX * dpr, cy = head.cy * dpr, tuft = head.tuft * dpr;
    // The root, where the tip lies when nothing bends: the hot spot.
    const ox = this.margin.x * dpr + tipX, oy = this.margin.y * dpr + cy;
    // The hairs on the paper run from the root back to the engine's tip.
    const tx = n.trailX * dpr, ty = n.trailY * dpr;
    const trail = Math.hypot(tx, ty);
    const lay = Math.min(0.75, trail / tuft);
    const uc = 1 - lay;
    const shorten = n.press * (0.14 + 0.1 * head.softness);
    const ferrule = uc * tuft * (1 - shorten);
    const splay = n.press * (0.22 + 0.4 * head.softness);
    // On the sheet the hairs are pressed out to the stroke's width, just as the engine lays its
    // footprint: as wide as the stroke at the root, narrowing to the tip.
    // A touch wider than the footprint, for the ink that runs out from under the hairs.
    // Opened out in a bowl, a little wider again.
    const wide = n.width * dpr * 1.12 * (1 + 0.15 * n.spread);
    const fit = Math.min(1, wide / 1.5);
    // The hairs on the paper: a curve leaving the root along the brush and bending to the tip.
    // It reaches out along the brush only as far as the tip lies that way.
    const qx = -0.5 * Math.max(0, -tx) - 0.15 * trail;

    // The ferrule and handle keep their shape.
    const root = Math.ceil(tipX + tuft);
    c.setTransform(1, 0, 0, 1, ox + ferrule + (root - tipX - tuft), oy);
    c.drawImage(src, root, 0, src.width - root, H, 0, -cy, src.width - root, H);
    // u: 0 at the ferrule, 1 at the tip.
    for (let x = root - 1; x >= Math.floor(tipX); x--) {
      const u = Math.min(1, Math.max(0, 1 - (x + 0.5 - tipX) / tuft));
      let px: number, py: number, dx: number, dy: number, perU: number;
      if (u <= uc || lay < 1e-3) {
        // From the ferrule straight down to the root.
        const t = uc > 0 ? u / uc : 1;
        px = ferrule * (1 - t);
        py = 0;
        dx = 1;
        dy = 0;
        perU = ferrule / Math.max(1e-3, uc);
      } else {
        const t = (u - uc) / lay;
        px = 2 * t * (1 - t) * qx + t * t * tx;
        py = t * t * ty;
        // Towards the handle, along the curve.
        dx = -(2 * (1 - t) * qx + 2 * t * (tx - qx));
        dy = -(2 * t * ty);
        const l = Math.hypot(dx, dy);
        perU = l / lay;
        if (l < 1e-3) (dx = 1), (dy = 0);
        else (dx /= l), (dy /= l);
      }
      // Device px along the curve for one column of the head.
      const len = Math.max(0.05, perU / tuft);
      let sy = 1 + splay * Math.pow(u, 1.3) * (1 - 0.35 * u * u);
      if (fit > 0) {
        const own = Math.max(0.5, head.profile[x] ?? 0);
        let want: number;
        if (u <= uc || lay < 1e-3) {
          // Down to the root the tuft goes from its own width to the stroke's.
          const t = uc > 0 ? u / uc : 1;
          const k = t * t * (3 - 2 * t);
          want = own + (wide - own) * k;
        } else {
          // Drawn to a point a little inside the footprint's rounded end, as hairs lie.
          want = wide * (0.06 + 0.94 * Math.pow(1 - (u - uc) / lay, 1.2));
        }
        sy += (Math.min(6, Math.max(0.2, want / own)) - sy) * fit;
      }
      c.setTransform(dx * len, dy * len, -dy * sy, dx * sy, ox + px, oy + py);
      const over = 0.4 / len;
      c.drawImage(src, x, 0, 1, H, -0.5 - over / 2, -cy, 1 + over, H);
    }
    c.setTransform(1, 0, 0, 1, 0, 0);
    if (n.under > 0.01) this.submerge(c, head, n, ox);
    const sc = this.shade.getContext('2d')!;
    sc.setTransform(1, 0, 0, 1, 0, 0);
    sc.globalCompositeOperation = 'copy';
    sc.drawImage(this.bent, 0, 0);
    sc.globalCompositeOperation = 'source-in';
    sc.fillStyle = 'rgb(28 18 10)';
    sc.fillRect(0, 0, this.shade.width, this.shade.height);
    sc.globalCompositeOperation = 'source-over';
  }

  /**
   * The brush pushed into a bowl: the surface crosses it partway up the tuft, and below that
   * the liquid hides it, all but entirely in ink, dimmed and tinted in clear water. Above the
   * line the hairs are wet.
   */
  private submerge(c: CanvasRenderingContext2D, head: Head, n: State, ox: number) {
    const dpr = this.dpr;
    const look = this.look!;
    const tuft = head.tuft * dpr;
    const H = this.bent.height;
    // How far up the brush from the hot spot the surface lies: further the harder it is pushed.
    // It cannot lie past the edge of the liquid, or the brush would seem to come out of the wall.
    const xe = ox + Math.min(tuft * (0.1 + 0.2 * n.press), Math.max(0, this.room - 3) * dpr) * n.under;
    const soft = Math.max(3 * dpr, tuft * 0.08);
    const keep = this.water ? 0.5 : 0.03;
    const sink = n.under;
    const ink = (a: number) => `rgb(${look.ink.map((v) => Math.round(v * 255 * 0.9)).join(' ')} / ${a})`;

    // Wet above the line: ink (or water) drawn up into the hairs.
    let g = c.createLinearGradient(xe, 0, xe + tuft * 0.16, 0);
    g.addColorStop(0, this.water ? `rgb(20 24 26 / ${0.28 * sink})` : ink(0.6 * sink));
    g.addColorStop(1, 'rgb(0 0 0 / 0)');
    c.globalCompositeOperation = 'source-atop';
    c.fillStyle = g;
    c.fillRect(xe - soft, 0, tuft * 0.16 + soft, H);
    if (this.water) {
      // Seen through clear water, a little cooler and paler.
      c.fillStyle = `rgb(170 205 214 / ${0.22 * sink})`;
      c.fillRect(0, 0, xe, H);
    }
    // Under the surface.
    g = c.createLinearGradient(xe - soft, 0, xe + soft * 0.4, 0);
    g.addColorStop(0, `rgb(0 0 0 / ${(1 - keep) * sink})`);
    g.addColorStop(1, 'rgb(0 0 0 / 0)');
    c.globalCompositeOperation = 'destination-out';
    c.fillStyle = g;
    c.fillRect(0, 0, xe + soft * 0.4, H);

    c.globalCompositeOperation = 'source-over';
  }
}
