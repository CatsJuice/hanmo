// Controls drawn on the canvas: glass buttons and pills, and what goes inside a glass panel
// (sliders, chips, steppers, rows, menu items, text fields), plus popovers and dialogs.
import type { Rect } from './compositor';
import type { TextStyle } from './sprites';
import { clearArea } from '../insets';
import type { PEvent, Region, UI } from './ui';

export type C = [number, number, number, number];

/** How the interface looks over the desk in use. */
export interface Look {
  /** Dark glass and light lettering. */
  night: boolean;
  /** Lettering on glass. */
  ink: C;
  /** Lettering straight on the desk. */
  deskInk: C;
  /** Lettering on the desk gets a shadow (dark desks). */
  deskShadow: boolean;
}

export const alpha = (c: C, a: number): C => [c[0], c[1], c[2], c[3] * a];
export const RED: C = [0.898, 0.282, 0.302, 1];
export const BLUE: C = [0.04, 0.52, 1, 1];
export const SERIF = (size: number, weight = 400, spacing = 0): TextStyle => ({ size, weight, serif: true, spacing });
export const SANS = (size: number, weight = 400): TextStyle => ({ size, weight });

export const inside = (r: Rect, x: number, y: number) => x >= r.x && y >= r.y && x <= r.x + r.w && y <= r.y + r.h;

/** Lettering straight on the desk; on a dark desk it casts a little shadow. */
export function deskText(ui: UI, key: string, str: string, style: TextStyle, x: number, y: number, look: Look, opts: { align?: 'left' | 'center' | 'right'; opacity?: number; maxWidth?: number } = {}) {
  if (look.deskShadow) ui.text(`${key}.sh`, str, style, x, y + 1, [0, 0, 0, 0.55 * (opts.opacity ?? 1)], opts);
  return ui.text(key, str, style, x, y, alpha(look.deskInk, opts.opacity ?? 1), opts);
}

// MARK: Glass buttons

export interface GlassButtonOpts {
  x: number;
  y: number;
  size?: number;
  icon: string;
  look: Look;
  onClick?: (p: PEvent) => void;
  disabled?: boolean;
  active?: boolean;
  /** Shown filled in: the tool this button stands for is the one in use. */
  filled?: boolean;
  /** A label for the hover tip. */
  label?: string;
  /** Not drawn (it has turned into a panel), though it still takes the pointer. */
  hidden?: boolean;
}

// A glass control held down, as iOS 26 does it: under the finger the glass swells and lights up
// (the whole of it brightens, most of all where it's touched); dragged, it reaches after the finger
// like a drop of liquid, longer towards it and thinner across, against a rubber band; let go, it
// springs back with a little wobble. Every value is a spring, and a quick tap is held lit for a
// moment, so it always swells and settles rather than blinking. Near other glass it flows into it.

const SWELL = { stiffness: 420, damping: 20 };
const LIGHT = { stiffness: 260, damping: 26 };
/** Loose enough to wobble when let go. */
const PULL = { stiffness: 420, damping: 24 };
/** Swollen this much when held, and a little under the pointer. */
const PRESSED = 1.08;
const HOVERED = 1.03;
/** The furthest the glass reaches, as a share of its smaller side, however far the finger goes. */
const REACH = 0.16;
/** Of the reach: how much the glass moves, grows along it and thins across it. */
const SHIFT = 0.45;
const GROW = 0.5;
const THIN = 0.2;
/** Let go this far past the edge (in sizes) and it's no press at all. */
const CANCEL = 0.6;
/** A tap stays lit at least this long (s). */
const TAP_HOLD = 0.14;

/** As far as `d`, but never further than `limit`: a rubber band. */
const rubber = (d: number, limit: number) => (limit <= 0 ? 0 : limit * (1 - 1 / ((d / limit) * 0.8 + 1)));

interface Liquid {
  /** The glass's capsule as it is now. */
  rect: Rect;
  radius: number;
  press?: { amount: number; x: number; y: number };
  /** What lies on the glass rides with it: moved by this much and swollen (never stretched). */
  dx: number;
  dy: number;
  scale: number;
  /** The pointer handlers that drive it; `click` is the control's own. */
  handlers: (click: ((p: PEvent) => void) | undefined) => Pick<Region, 'onDown' | 'onMove' | 'onClick' | 'onUp'>;
}

/** The glass capsule `base` (at rest) as the pointer holds, drags and lets it go. */
function liquid(ui: UI, key: string, base: Rect, disabled = false): Liquid {
  const st = ui.state(`${key}.liquid`, () => ({ x: 0, y: 0, downAt: -1 }));
  const held = !!ui.pressing(key) && !disabled;
  const lit = held || (st.downAt >= 0 && ui.t - st.downAt < TAP_HOLD);
  if (lit && !held) ui.wantsFrame = true;
  const hovered = ui.hover === key && !disabled;
  const cx = base.x + base.w / 2, cy = base.y + base.h / 2;
  const side = Math.min(base.w, base.h);
  let tx = 0, ty = 0;
  if (held) {
    const fx = st.x - cx, fy = st.y - cy, d = Math.hypot(fx, fy);
    const k = d > 0 ? rubber(d, side * REACH) / d : 0;
    tx = fx * k;
    ty = fy * k;
  }
  const swell = ui.spring(`${key}.swell`, lit ? PRESSED : hovered ? HOVERED : 1, SWELL);
  const light = Math.max(0, ui.spring(`${key}.light`, lit ? 1 : 0, LIGHT));
  const dx = ui.spring(`${key}.px`, tx, PULL), dy = ui.spring(`${key}.py`, ty, PULL);
  const sw = base.w * swell, sh = base.h * swell;
  const w = Math.max(sw * 0.6, sw + Math.abs(dx) * GROW - Math.abs(dy) * THIN);
  const h = Math.max(sh * 0.6, sh + Math.abs(dy) * GROW - Math.abs(dx) * THIN);
  const mx = cx + dx * SHIFT, my = cy + dy * SHIFT;
  const at = (p: PEvent) => {
    st.x = p.x;
    st.y = p.y;
  };
  /** Still on the control (or near enough) to count as a press of it. */
  const near = (p: PEvent) => {
    const ox = Math.max(0, Math.abs(p.x - cx) - base.w / 2), oy = Math.max(0, Math.abs(p.y - cy) - base.h / 2);
    return Math.hypot(ox, oy) <= side * CANCEL;
  };
  return {
    rect: { x: mx - w / 2, y: my - h / 2, w, h },
    radius: Math.min(w, h) / 2,
    press: light > 0.002 ? { amount: Math.min(1, light), x: st.x, y: st.y } : undefined,
    dx: dx * SHIFT,
    dy: dy * SHIFT,
    scale: swell,
    handlers: (click) => ({
      onDown: (p) => {
        if (disabled) return true;
        at(p);
        st.downAt = ui.t;
        return true;
      },
      onMove: at,
      // A press that wandered is still one, unless it was let go well off the control.
      onUp: (p) => !disabled && p.moved && near(p) && click?.(p),
      onClick: (p) => !disabled && click?.(p),
    }),
  };
}

/** A round glass control that swells under the pointer, lights up and reaches after it. */
export function glassButton(ui: UI, key: string, o: GlassButtonOpts) {
  const size = o.size ?? 44;
  const hovered = ui.hover === key && !o.disabled;
  const cx = o.x + size / 2, cy = o.y + size / 2;
  const lq = liquid(ui, key, { x: o.x, y: o.y, w: size, h: size }, o.disabled);
  const scale = lq.scale;
  const r = lq.rect;
  const active = ui.spring(`${key}.active`, o.active ? 1 : 0);
  const filled = ui.spring(`${key}.filled`, o.filled ? 1 : 0, { stiffness: 500, damping: 40 });
  if (o.hidden) {
    ui.region({ id: key, x: o.x, y: o.y, w: size, h: size, circle: true, cursor: 'pointer', onClick: (p) => !o.disabled && o.onClick?.(p) });
    return;
  }
  ui.glass(key, r, lq.radius, 'regular', o.look.night, {
    press: lq.press,
    tint: active > 0.01 ? (o.look.night ? [1, 1, 1, 0.16 * active] : [1, 1, 1, 0.5 * active]) : undefined,
    fuse: true,
  });
  if (filled > 0.01) ui.rect(`${key}.fill`, r, lq.radius, { fill: o.look.night ? [0.95, 0.95, 0.95, 0.9 * filled] : [0.1, 0.1, 0.11, 0.86 * filled] });
  const plain: C = o.look.night ? [1, 1, 1, 0.92] : [0, 0, 0, 0.82];
  const inverse: C = o.look.night ? [0.1, 0.1, 0.11, 1] : [1, 1, 1, 1];
  const ink = filled > 0.5 ? inverse : plain;
  ui.icon(`${key}.icon`, o.icon, Math.round((size >= 40 ? 20 : 17) * scale), cx + lq.dx, cy + lq.dy, alpha(ink, o.disabled ? 0.35 : 1), 2.1);
  ui.region({
    id: key,
    x: o.x,
    y: o.y,
    w: size,
    h: size,
    circle: true,
    cursor: o.disabled ? 'default' : 'pointer',
    ...lq.handlers(o.onClick),
  });
  if (hovered && o.label) tip(ui, key, o.label, cx, o.y + size + 8, o.look);
}

/** The name of a control, shown after the pointer has rested on it a moment. */
function tip(ui: UI, key: string, label: string, cx: number, y: number, look: Look) {
  const st = ui.state(`${key}.tip`, () => ({ since: ui.t }));
  if (ui.t - st.since < 0.7) {
    ui.wantsFrame = true;
    return;
  }
  const style = SANS(12, 500);
  const w = ui.sprites.measure(label, style).width + 16;
  const x = Math.max(8, Math.min(ui.width - w - 8, cx - w / 2));
  ui.rect(`${key}.tipbg`, { x, y, w, h: 24 }, 12, { fill: look.night ? [0.12, 0.12, 0.13, 0.92] : [1, 1, 1, 0.94], shadow: { dx: 0, dy: 2, blur: 6, color: [0, 0, 0, 0.18] } });
  ui.text(`${key}.tiptx`, label, style, x + 8, y + 5, look.night ? [1, 1, 1, 0.9] : [0, 0, 0, 0.8]);
}

/** Resets the hover tip timer of `key` when the pointer is elsewhere. */
export function resetTip(ui: UI, key: string) {
  if (ui.hover !== key) ui.state(`${key}.tip`, () => ({ since: 0 })).since = ui.t;
}

export interface PillOpts {
  x: number;
  y: number;
  icon: string;
  label: string;
  look: Look;
  onClick?: (p: PEvent) => void;
  disabled?: boolean;
  /** Measure only. */
  dry?: boolean;
}

/** A glass capsule with an icon and a word. Returns its width. */
export function pill(ui: UI, key: string, o: PillOpts) {
  const style = SERIF(16, 600);
  const tw = ui.sprites.measure(o.label, style).width;
  // Optical balance: the icon side sits a little tighter than the text side.
  const padL = 15, icon = 18, gap = 7, padR = 20;
  const w = padL + icon + gap + tw + padR, h = 44;
  if (o.dry) return w;
  const cy = o.y + h / 2;
  const lq = liquid(ui, key, { x: o.x, y: o.y, w, h }, o.disabled);
  ui.glass(key, lq.rect, lq.radius, 'regular', o.look.night, { press: lq.press, fuse: true });
  const ink = alpha(o.look.night ? [1, 1, 1, 0.92] : [0, 0, 0, 0.85], o.disabled ? 0.4 : 1);
  // The lettering rides with the glass, but is not swollen: it would blur.
  ui.icon(`${key}.icon`, o.icon, icon, o.x + padL + icon / 2 + lq.dx, cy + lq.dy, ink, 2.2);
  ui.text(`${key}.label`, o.label, style, o.x + padL + icon + gap + lq.dx, cy - 11 + lq.dy, ink);
  ui.region({
    id: key,
    x: o.x,
    y: o.y,
    w,
    h,
    cursor: o.disabled ? 'default' : 'pointer',
    ...lq.handlers(o.onClick),
  });
  return w;
}

// MARK: Inside panels

/** Lettering colours inside a glass panel. */
export const panelInk = (look: Look): C => (look.night ? [0.95, 0.95, 0.95, 1] : [0.11, 0.11, 0.12, 1]);

// Section titles and slider ends are SwiftUI's serif design on iOS, which for Chinese falls back
// to the system sans (PingFang), so they are sans here too.
export function sectionTitle(ui: UI, key: string, title: string, x: number, y: number, look: Look) {
  ui.text(key, title, SANS(13, 600), x, y, alpha(panelInk(look), 0.6));
  return 21;
}

export function note(ui: UI, key: string, str: string, x: number, y: number, w: number, look: Look) {
  // The system's line height for 12 pt text: about 14.5 pt.
  return ui.paragraph(key, str, SANS(12), x, y, w, alpha(panelInk(look), 0.6), 1.2);
}

/** A soft highlight behind a row under the pointer or chosen. */
function rowBackground(ui: UI, key: string, r: Rect, radius: number, selected: boolean, look: Look) {
  const h = ui.spring(`${key}.hl`, ui.hover === key ? 1 : 0, { stiffness: 600, damping: 40 });
  const a = (selected ? 0.14 : 0) + h * 0.1;
  if (a > 0.003) ui.rect(`${key}.bg`, r, radius, { fill: look.night ? [1, 1, 1, a * 0.9] : [0.5, 0.5, 0.5, a] });
}

export interface SliderOpts {
  x: number;
  y: number;
  w: number;
  value: number;
  min?: number;
  max?: number;
  left: string;
  right: string;
  look: Look;
  onChange: (v: number) => void;
}

// The knob of a switch or slider as on iOS 26/27, measured frame by frame off the simulator: at
// rest a plain white 37 x 24 capsule. It is one element throughout: pressed, over some 65 ms the
// white thins into frosted glass and the glass clears as it swells into a 60 x 39.5 lens (see
// GLASS_LENS_FS). Let go, it frosts over, shrinks back as it slides across and whitens into the
// knob over 200 ms. A tap holds the lens for 200 ms, so a switch's knob crosses as a lens.
const KNOB_W = 37, KNOB_H = 24, LENS_W = 60, LENS_H = 39.5;
const GLASS_IN = 0.065, GLASS_OUT = 0.2, MIN_HOLD = 0.2;

interface KnobState {
  held: boolean;
  /** When it was pressed, and how far it had swollen by then (picked up again on the way back). */
  pressT: number;
  m0: number;
  /** Let go: when, and how it looked then. */
  t0: number;
  size: number;
  frost: number;
  solid: number;
  from: number;
  fromFrost: number;
  fromSolid: number;
}

/** How the knob of `key` looks this frame: its size (0 knob … 1 lens), frost and solidity. */
function knobLook(ui: UI, key: string, pressed: boolean) {
  const st = ui.state(`${key}.glass`, (): KnobState => ({ held: false, pressT: 0, m0: 0, t0: 0, size: 0, frost: 1, solid: 1, from: 0, fromFrost: 1, fromSolid: 1 }));
  if (pressed && !st.held) Object.assign(st, { held: true, pressT: ui.t, m0: 1 - Math.sqrt(Math.max(0, 1 - Math.min(1, st.size))) });
  // A quick tap is held a little longer.
  const held = pressed || (st.held && ui.t - st.pressT < MIN_HOLD);
  if (held) {
    const m = Math.min(1, st.m0 + (ui.t - st.pressT) / GLASS_IN);
    ui.wantsFrame = true;
    st.size = 1 - (1 - m) * (1 - m);
    st.frost = 1 - smooth(0.2, 1, m);
    st.solid = 1 - smooth(0, 0.4, m);
    return { size: st.size, frost: st.frost, solid: st.solid };
  }
  if (st.held) Object.assign(st, { held: false, t0: ui.t, from: st.size, fromFrost: st.frost, fromSolid: st.solid });
  const from = st.from;
  if (from <= 0 && st.fromSolid >= 1) return { size: 0, frost: 1, solid: 1 };
  const u = Math.min(1, (ui.t - st.t0) / GLASS_OUT);
  if (u < 1) ui.wantsFrame = true;
  st.size = from * shrink(u);
  st.frost = Math.max(st.fromFrost, smooth(0, 0.4, u));
  st.solid = Math.max(st.fromSolid, smooth(0.7, 1, u));
  if (u >= 1) Object.assign(st, { from: 0, fromSolid: 1 });
  return { size: st.size, frost: st.frost, solid: u < 1 ? st.solid : 1 };
}

function knob(ui: UI, key: string, cx: number, cy: number, held: boolean, look: Look, opts: { stretch?: number; shadow?: boolean; disabled?: boolean } = {}) {
  const k = knobLook(ui, key, held && !opts.disabled);
  const size = Math.max(0, k.size);
  const st = (opts.stretch ?? 0) * Math.min(1, size);
  const kw = (KNOB_W + (LENS_W - KNOB_W) * size) * (1 + st), kh = (KNOB_H + (LENS_H - KNOB_H) * size) * (1 - st * 0.4);
  // The lens sits half a point below the knob's centre.
  const r = { x: cx - kw / 2, y: cy - kh / 2 + 0.5 * size, w: kw, h: kh };
  if (k.solid >= 0.999 && size < 0.001) {
    // At rest: the same white knob the lens draws when solid, without the glass's cost.
    ui.rect(`${key}.knob`, r, kh / 2, {
      fill: [0.988, 0.988, 0.988, opts.disabled ? 0.7 : 1],
      // The slider's knob casts a soft shadow; the switch's sits flat in its track.
      shadow: opts.shadow ? { dx: 0, dy: 1, blur: 5, color: [0, 0, 0, 0.12] } : undefined,
    });
  } else {
    ui.glass(`${key}.lens`, r, kh / 2, 'lens', look.night, { strength: 1, frost: k.frost, solid: k.solid, knobShadow: opts.shadow });
  }
  return size;
}

/** How lens-sized the knob still is, `u` of the way through letting go: within the first frames
 * it drops to about half, holds near there while it slides across, then eases to knob size. */
const shrink = (u: number) => (u < 0.15 ? 1 - 0.55 * smooth(0, 0.15, u) : 0.45 * (1 - smooth(0.15, 0.75, u)));

const smooth = (a: number, b: number, v: number) => {
  const t = Math.min(1, Math.max(0, (v - a) / (b - a)));
  return t * t * (3 - 2 * t);
};

/** Words at each end and a track with a knob between them, as the iOS 26/27 slider. Height 28. */
export function slider(ui: UI, key: string, o: SliderOpts) {
  const ink = panelInk(o.look);
  const style = SANS(13);
  const lw = o.left ? ui.sprites.measure(o.left, style).width : 0;
  const rw = o.right ? ui.sprites.measure(o.right, style).width : 0;
  const h = 28, cy = o.y + h / 2;
  ui.text(`${key}.l`, o.left, style, o.x, cy - 9, ink);
  ui.text(`${key}.r`, o.right, style, o.x + o.w - rw, cy - 9, ink);
  // SwiftUI's HStack spacing: 8 pt between the words and the track.
  const tx = o.x + lw + 8, tw = o.w - lw - rw - 16;
  const min = o.min ?? 0, max = o.max ?? 1;
  const f = Math.min(1, Math.max(0, (o.value - min) / (max - min)));
  // A 6 pt track: system blue up to the knob's centre, a 10% shade after it. The knob keeps
  // inside the track, its ends at the track's ends.
  const kx = tx + KNOB_W / 2 + f * (tw - KNOB_W);
  ui.rect(`${key}.track`, { x: tx, y: cy - 3, w: tw, h: 6 }, 3, { fill: o.look.night ? [1, 1, 1, 0.16] : [0, 0, 0, 0.1] });
  ui.rect(`${key}.fill`, { x: tx, y: cy - 3, w: kx - tx, h: 6 }, 3, { fill: o.look.night ? [0.04, 0.52, 1, 1] : [0, 0.478, 1, 1] });
  knob(ui, key, kx, cy, !!ui.pressing(key), o.look, { shadow: true });
  const set = (p: PEvent) => o.onChange(min + Math.min(1, Math.max(0, (p.x - tx - KNOB_W / 2) / (tw - KNOB_W))) * (max - min));
  ui.region({ id: key, x: tx - 12, y: o.y, w: tw + 24, h, cursor: 'pointer', onDown: set, onMove: set });
  return h;
}

/**
 * A line with a switch at its end, after the Liquid Glass switch of iOS 26/27: at rest a white
 * capsule on a coloured track; held, the knob swells into a glass lens the track shows through
 * (smaller), can be slid across, stretches as it moves, and settles back to white when let go.
 * Returns its height (44).
 */
export function toggle(ui: UI, key: string, x: number, y: number, w: number, label: string, on: boolean, look: Look, onChange: (v: boolean) => void, disabled = false) {
  const ink = panelInk(look);
  const h = 44;
  ui.text(`${key}.tx`, label, SANS(15), x, y + h / 2 - 10, alpha(ink, disabled ? 0.4 : 1));

  // Track 63 x 28 with the 37 x 24 knob 2 pt in from its ends, as measured on iOS.
  const tw = 63, th = 28, tx = x + w - tw, ty = y + (h - th) / 2;
  const inset = 2;
  const travel = tw - KNOB_W - 2 * inset;
  const st = ui.state(`${key}.hold`, () => ({ held: false, from: 0, at: null as number | null, lastK: on ? 1 : 0 }));

  // Where the knob is, 0 (off) to 1 (on): under the finger while it is slid; let go, it crosses
  // in about 140 ms, as on iOS.
  const k = ui.spring(`${key}.k`, st.at ?? (on ? 1 : 0), st.at !== null ? { stiffness: 1400, damping: 60 } : { stiffness: 450, damping: 42 });
  const speed = (k - st.lastK) / Math.max(ui.dt, 1 / 240);
  st.lastK = k;

  // The track's colour follows behind the knob, easing into the new side's over about 300 ms;
  // the green is laid over the grey, so halfway it is a pale green, as on iOS. Measured in this
  // panel: off is a 34% shade of what is under it, on a full (0, 199, 71) green.
  const c = Math.min(1, Math.max(0, ui.spring(`${key}.c`, st.at ?? (on ? 1 : 0), { stiffness: 160, damping: 26 })));
  const offFill: C = look.night ? [1, 1, 1, 0.22] : [0, 0, 0, 0.34];
  const onFill: C = look.night ? [0.19, 0.82, 0.35, 1] : [0, 0.78, 0.278, 1];
  const track = { x: tx, y: ty, w: tw, h: th };
  if (c < 0.999) ui.rect(`${key}.track`, track, th / 2, { fill: offFill, opacity: disabled ? 0.45 : 1 });
  if (c > 0.001) ui.rect(`${key}.on`, track, th / 2, { fill: onFill, opacity: c * (disabled ? 0.45 : 1) });

  // Moving, the held knob stretches along the way it goes and thins.
  const stretch = Math.min(0.16, Math.abs(speed) * 0.012);
  knob(ui, key, tx + inset + KNOB_W / 2 + k * travel, ty + th / 2, st.held, look, { stretch, disabled });

  const clamp = (v: number) => Math.min(1, Math.max(0, v));
  ui.region({
    id: key,
    x,
    y,
    w,
    h,
    cursor: disabled ? 'default' : 'pointer',
    handOffAxis: 'y',
    onDown: () => {
      if (disabled) return true;
      st.held = true;
      st.from = on ? 1 : 0;
      st.at = null;
      return true;
    },
    onMove: (p) => {
      if (!st.held || !p.moved) return;
      st.at = clamp(st.from + (p.x - p.startX) / travel);
    },
    onUp: () => {
      if (!st.held) return;
      st.held = false;
      // Slid: it lands on the nearer side. Tapped: it flips.
      const next = st.at !== null ? st.at > 0.5 : !on;
      st.at = null;
      if (next !== on) onChange(next);
    },
    onCancel: () => {
      st.held = false;
      st.at = null;
    },
  });
  return h;
}

/** A capsule that can be chosen. Returns its width; height 34. */
export function chip(ui: UI, key: string, x: number, y: number, label: string, selected: boolean, look: Look, onClick: () => void, dry = false) {
  const style = SANS(14, selected ? 600 : 400);
  const w = ui.sprites.measure(label, style).width + 24;
  if (dry) return w;
  const ink = panelInk(look);
  const hov = ui.spring(`${key}.hl`, ui.hover === key ? 1 : 0, { stiffness: 600, damping: 40 });
  ui.rect(`${key}.bg`, { x, y, w, h: 34 }, 17, {
    fill: selected ? (look.night ? [0.95, 0.95, 0.95, 0.9] : [0.11, 0.11, 0.12, 0.88]) : look.night ? [1, 1, 1, 0.12 + 0.06 * hov] : [0.5, 0.5, 0.5, 0.14 + 0.06 * hov],
  });
  ui.text(`${key}.tx`, label, style, x + 12, y + 8, selected ? (look.night ? [0.11, 0.11, 0.12, 1] : [1, 1, 1, 1]) : ink);
  ui.region({ id: key, x, y, w, h: 34, cursor: 'pointer', onClick });
  return w;
}

/** Lays chips out in rows of `width`. Returns the height. */
export function chipRows(ui: UI, key: string, x: number, y: number, width: number, items: { label: string; selected: boolean; onClick: () => void }[], look: Look, wrap = true) {
  let cx = x, cy = y;
  items.forEach((it, i) => {
    const w = chip(ui, `${key}.${i}`, 0, 0, it.label, it.selected, look, it.onClick, true);
    if (wrap && cx > x && cx + w > x + width) {
      cx = x;
      cy += 40;
    }
    chip(ui, `${key}.${i}`, cx, cy, it.label, it.selected, look, it.onClick);
    cx += w + 6;
  });
  return cy - y + 34;
}

/** A label and − / + buttons. Returns its width; height 30. */
export function stepper(ui: UI, key: string, x: number, y: number, label: string, value: number, min: number, max: number, look: Look, onChange: (v: number) => void) {
  const ink = panelInk(look);
  const style = SANS(14);
  ui.text(`${key}.label`, label, style, x, y + 6, ink);
  const bx = x + Math.max(56, ui.sprites.measure(label, style).width + 8);
  const btn = (k: string, bxx: number, icon: string, enabled: boolean, next: number) => {
    const hov = ui.spring(`${key}.${k}.hl`, ui.hover === `${key}.${k}` && enabled ? 1 : 0, { stiffness: 600, damping: 40 });
    ui.rect(`${key}.${k}.bg`, { x: bxx, y, w: 34, h: 30 }, 8, { fill: look.night ? [1, 1, 1, 0.14 + 0.08 * hov] : [0.5, 0.5, 0.5, 0.15 + 0.08 * hov] });
    ui.icon(`${key}.${k}.ic`, icon, 14, bxx + 17, y + 15, alpha(ink, enabled ? 0.9 : 0.3), 2.2);
    ui.region({ id: `${key}.${k}`, x: bxx, y, w: 34, h: 30, cursor: enabled ? 'pointer' : 'default', onClick: () => enabled && onChange(next) });
  };
  btn('minus', bx, 'minus', value > min, Math.max(min, value - 1));
  btn('plus', bx + 38, 'plus', value < max, Math.min(max, value + 1));
  return bx + 72 - x;
}

export interface RowOpts {
  x: number;
  y: number;
  w: number;
  title: string;
  detail?: string;
  selected?: boolean;
  look: Look;
  onClick: () => void;
  /** Draws what leads the row inside the given box; its width. */
  lead?: { w: number; draw: (r: Rect) => void };
}

/** A choice with a title and a line of detail. Returns its height. */
export function rowChoice(ui: UI, key: string, o: RowOpts) {
  const ink = panelInk(o.look);
  const h = 50;
  const r = { x: o.x, y: o.y, w: o.w, h };
  rowBackground(ui, key, r, 10, !!o.selected, o.look);
  let tx = o.x + 10;
  if (o.lead) {
    o.lead.draw({ x: tx, y: o.y + 6, w: o.lead.w, h: h - 12 });
    tx += o.lead.w + 12;
  }
  const tw = o.w - (tx - o.x) - 34;
  if (o.detail) {
    ui.text(`${key}.t`, o.title, SERIF(15, 600), tx, o.y + 6, ink, { maxWidth: tw });
    ui.text(`${key}.d`, o.detail, SANS(12), tx, o.y + 28, alpha(ink, 0.6), { maxWidth: tw });
  } else {
    ui.text(`${key}.t`, o.title, SERIF(15, 600), tx, o.y + 15, ink, { maxWidth: tw });
  }
  if (o.selected) ui.icon(`${key}.check`, 'check', 16, o.x + o.w - 20, o.y + h / 2, ink, 2.4);
  ui.region({ id: key, ...r, cursor: 'pointer', onClick: o.onClick });
  return h;
}

/** A line in a menu. Height 42. */
export function menuItem(ui: UI, key: string, x: number, y: number, w: number, label: string, look: Look, onClick: () => void, opts: { icon?: string; destructive?: boolean } = {}) {
  const ink = opts.destructive ? RED : panelInk(look);
  rowBackground(ui, key, { x, y, w, h: 42 }, 12, false, look);
  let tx = x + 14;
  if (opts.icon) {
    ui.icon(`${key}.ic`, opts.icon, 16, tx + 8, y + 21, ink);
    tx += 26;
  }
  ui.text(`${key}.tx`, label, SANS(15), tx, y + 11, ink, { maxWidth: w - (tx - x) - 12 });
  ui.region({ id: key, x, y, w, h: 42, cursor: 'pointer', onClick });
  return 42;
}

export function menuWidth(ui: UI, items: { label: string; icon?: string }[]) {
  return Math.max(200, ...items.map((i) => ui.sprites.measure(i.label, SANS(15)).width + 28 + (i.icon ? 26 : 0) + 24));
}

/** A rounded button. Returns its width; height 40 (44 when `full`). */
export function button(ui: UI, key: string, x: number, y: number, label: string, role: 'primary' | 'destructive' | 'cancel', look: Look, onClick: () => void, opts: { w?: number; dry?: boolean; disabled?: boolean } = {}) {
  const style = SANS(15, 600);
  const w = opts.w ?? ui.sprites.measure(label, style).width + 36;
  if (opts.dry) return w;
  const h = opts.w ? 44 : 40;
  const pressed = !!ui.pressing(key);
  const hov = ui.spring(`${key}.hl`, pressed ? 2 : ui.hover === key ? 1 : 0, { stiffness: 600, damping: 40 });
  let fill: C, ink: C;
  if (role === 'destructive') {
    fill = RED;
    ink = [1, 1, 1, 1];
  } else if (role === 'primary') {
    fill = look.night ? [0.95, 0.95, 0.95, 0.9] : [0.11, 0.11, 0.12, 0.88];
    ink = look.night ? [0.11, 0.11, 0.12, 1] : [1, 1, 1, 1];
  } else {
    fill = look.night ? [1, 1, 1, 0.14] : [0.5, 0.5, 0.5, 0.15];
    ink = panelInk(look);
  }
  const k = 1 - 0.06 * hov;
  ui.rect(`${key}.bg`, { x, y, w, h }, opts.w ? 12 : h / 2, { fill: [fill[0] * k, fill[1] * k, fill[2] * k, fill[3] * (opts.disabled ? 0.4 : 1)] });
  ui.text(`${key}.tx`, label, style, x + w / 2, y + h / 2 - 10, alpha(ink, opts.disabled ? 0.6 : 1), { align: 'center' });
  ui.region({ id: key, x, y, w, h, cursor: 'pointer', onClick: () => !opts.disabled && onClick() });
  return w;
}

// MARK: Text fields

export interface FieldOpts {
  x: number;
  y: number;
  w: number;
  h?: number;
  value: string;
  placeholder: string;
  style: TextStyle;
  color: C;
  onChange: (v: string) => void;
  onSubmit?: () => void;
  /** A box round it, as in a dialog. */
  boxed?: boolean;
  look: Look;
  autofocus?: boolean;
}

/** Text typed into a hidden input and drawn here, with a caret and the selection. */
export function textField(ui: UI, key: string, o: FieldOpts) {
  const h = o.h ?? 44;
  const rect = { x: o.x, y: o.y, w: o.w, h };
  const focused = ui.focus === key;
  const state = { id: key, value: o.value, onChange: o.onChange, onSubmit: o.onSubmit, rect, style: o.style };
  if (focused) ui.updateField(state);
  const auto = ui.state(`${key}.auto`, () => ({ done: false }));
  if (o.autofocus && !auto.done && !ui.measuring) {
    auto.done = true;
    queueMicrotask(() => ui.focusField(state));
  }
  if (o.boxed) {
    const ink = panelInk(o.look);
    ui.rect(`${key}.box`, rect, 10, { fill: o.look.night ? [1, 1, 1, 0.08] : [0.5, 0.5, 0.5, 0.08], stroke: alpha(ink, focused ? 0.55 : 0.22), strokeWidth: 1 });
  }
  const pad = o.boxed ? 12 : 0;
  const m = ui.sprites.measure('国', o.style);
  const ty = o.y + (h - (m.ascent + m.descent)) / 2;
  const tx = o.x + pad, tw = o.w - 2 * pad;
  const sc = ui.state(`${key}.txsc`, () => ({ x: 0 }));
  if (!focused) sc.x = 0;
  ui.pushClip({ x: tx - 1, y: o.y, w: tw + 2, h });
  if (o.value) {
    if (focused) {
      const { start, end } = ui.selection;
      const totalW = ui.sprites.measure(o.value, o.style).width;
      const caretX = ui.sprites.measure(o.value.slice(0, end), o.style).width;
      const maxScroll = Math.max(0, totalW + 4 - tw);
      if (caretX - sc.x > tw - 4) sc.x = caretX - (tw - 4);
      if (caretX - sc.x < 0) sc.x = caretX;
      sc.x = Math.min(maxScroll, Math.max(0, sc.x));
      if (end > start) {
        const a = ui.sprites.measure(o.value.slice(0, start), o.style).width, b = caretX;
        ui.rect(`${key}.sel`, { x: tx - sc.x + a, y: ty, w: b - a, h: m.ascent + m.descent }, 2, { fill: [BLUE[0], BLUE[1], BLUE[2], 0.3] });
      }
      ui.text(`${key}.v`, o.value, o.style, tx - sc.x, ty, o.color);
    } else {
      ui.text(`${key}.v`, o.value, o.style, tx, ty, o.color, { maxWidth: tw });
    }
  } else {
    ui.text(`${key}.ph`, o.placeholder, o.style, tx, ty, alpha(o.color, 0.45), { maxWidth: tw });
  }
  if (focused && ui.caretOn) {
    const cx = ui.sprites.measure(o.value.slice(0, ui.selection.end), o.style).width - sc.x;
    ui.rect(`${key}.caret`, { x: tx + cx, y: ty + 1, w: 2, h: m.ascent + m.descent - 2 }, 1, { fill: BLUE });
  }
  ui.popClip();
  ui.region({ id: key, ...rect, cursor: 'text', onClick: () => ui.focusField(state) });
  return h;
}

// MARK: Popovers and dialogs

export interface PopoverOpts {
  open: boolean;
  /** What it points at. */
  anchor: Rect;
  width: number;
  look: Look;
  onClose: () => void;
  side?: 'auto' | 'left';
  maxHeight?: number;
  padding?: number;
  /** Lays the content out from its top left; returns its height. */
  content: (x: number, y: number, w: number) => number;
  /**
   * The glass control at `anchor` turns into the panel (and back): the shape moves and swells from
   * the control's, the control's glyph blurs away and the content blurs in. The caller hides its
   * own control while this returns more than 0.
   */
  morph?: {
    radius: number;
    icon?: string;
    iconSize?: number;
    /** 'over' (default): the panel covers the control, corner on corner. 'below': it opens under it. */
    place?: 'over' | 'below';
    /** Which side of the panel lines up with the control's: 'auto' (default) takes the nearer one. */
    align?: 'auto' | 'right';
  };
}

/** Scrolls content taller than its frame. Returns the offset to draw it at. */
export function scroller(ui: UI, key: string, frame: Rect, contentH: number) {
  const st = ui.state(`${key}.scroll`, () => ({ y: 0, v: 0, drag: null as null | { y: number; start: number; t: number } }));
  const max = Math.max(0, contentH - frame.h);
  if (!st.drag && Math.abs(st.v) > 1) {
    st.y += st.v * ui.dt;
    st.v *= Math.pow(0.04, ui.dt);
    ui.wantsFrame = true;
  }
  st.y = Math.min(max, Math.max(0, st.y));
  ui.region({
    id: `${key}.scroll`,
    ...frame,
    onWheel: (e) => {
      if (max <= 0) return false;
      st.y = Math.min(max, Math.max(0, st.y + e.deltaY));
      st.v = 0;
      return true;
    },
    onDown: (p) => {
      if (max <= 0) return false;
      st.drag = { y: p.y, start: st.y, t: ui.t };
      st.v = 0;
    },
    onMove: (p) => {
      if (!st.drag) return;
      const ny = Math.min(max, Math.max(0, st.drag.start - (p.y - st.drag.y)));
      st.v = (ny - st.y) / Math.max(ui.dt, 1 / 120);
      st.y = ny;
    },
    onUp: () => (st.drag = null),
    onCancel: () => (st.drag = null),
  });
  return { offset: st.y, max };
}

/** A glass panel by `anchor`; a press outside it closes it. */
export function popover(ui: UI, key: string, o: PopoverOpts): number {
  const clear = clearArea(ui.width, ui.height);
  // No wider than a small phone leaves room for.
  o = { ...o, width: Math.min(o.width, clear.w - 20) };
  if (o.morph) return morphPopover(ui, key, o, o.morph);
  const shown = ui.spring(`${key}.shown`, o.open ? 1 : 0, { stiffness: 520, damping: 34 });
  const st = ui.state(`${key}.place`, () => ({ x: 0, y: 0, h: 0 }));
  if (!o.open && shown < 0.02) return 0;
  const pad = o.padding ?? 20;
  const innerW = o.width - 2 * pad;
  const contentH = ui.measure(() => o.content(0, 0, innerW));
  const maxH = Math.min(o.maxHeight ?? Infinity, clear.h - 20);
  const h = Math.min(contentH + 2 * pad, maxH);
  if (o.open) {
    const a = o.anchor, m = 10;
    let x: number, y: number;
    if (o.side === 'left' || a.x > ui.width * 0.6) {
      x = a.x - o.width - m;
      y = a.y + a.h / 2 - h / 2;
    } else {
      x = a.x + a.w / 2 - o.width / 2;
      y = a.y + a.h + m;
      if (y + h > clear.y + clear.h - m) y = a.y - h - m;
    }
    st.x = Math.max(clear.x + m, Math.min(clear.x + clear.w - o.width - m, x));
    st.y = Math.max(clear.y + m, Math.min(clear.y + clear.h - h - m, y));
    st.h = h;
  }
  // A press anywhere else closes it.
  if (o.open) ui.region({ id: `${key}.outside`, x: 0, y: 0, w: ui.width, h: ui.height, onDown: () => o.onClose(), onWheel: () => true });
  const k = 0.94 + 0.06 * shown;
  const fw = o.width * k, fh = st.h * k;
  const frame = { x: st.x + (o.width - fw) / 2, y: st.y + (st.h - fh) / 2, w: fw, h: fh };
  ui.glass(key, frame, 26 * k, 'regular', o.look.night, { strength: Math.min(1, shown), tint: o.look.night ? [0.1, 0.1, 0.11, 0.35] : [1, 1, 1, 0.45] });
  if (shown < 0.6) {
    ui.wantsFrame = true;
    return shown;
  }
  ui.region({ id: `${key}.body`, ...frame, onDown: () => true });
  const { offset } = scroller(ui, key, { x: st.x, y: st.y, w: o.width, h: st.h }, contentH + 2 * pad);
  ui.pushClip({ x: st.x, y: st.y + 2, w: o.width, h: st.h - 4 });
  ui.pushScroll(`${key}.scroll`);
  o.content(st.x + pad, st.y + pad - offset, innerW);
  ui.popScroll();
  ui.popClip();
  return shown;
}

const mix = (a: number, b: number, t: number) => a + (b - a) * t;

/** A popover that a glass control at `anchor` turns into, as iOS menus grow out of their button. */
function morphPopover(ui: UI, key: string, o: PopoverOpts, m: NonNullable<PopoverOpts['morph']>): number {
  // Two motions in turn, as in iOS: the control first flies, still a button, towards where the
  // panel goes (`go`), and only once well on its way swells into it (`grow`). On the way back it
  // shrinks to a button first, then flies home. Every part of it is a critically damped spring:
  // it eases out and comes to rest without overshooting.
  const prev = ui.state(`${key}.mprev`, () => ({ go: 0, grow: 0 }));
  const goTo = o.open ? 1 : prev.grow < 0.55 ? 0 : 1;
  const growTo = o.open ? (prev.go > 0.3 ? 1 : 0) : 0;
  const go = ui.spring(`${key}.go`, goTo, easeOut(o.open ? 480 : 620));
  const grow = ui.spring(`${key}.grow`, growTo, easeOut(o.open ? 400 : 820));
  // The control's glyph goes as the shape starts to swell; the content comes once it has begun
  // to, and on the way back leaves first.
  const gone = ui.spring(`${key}.gone`, o.open ? (prev.go > 0.3 ? 1 : 0) : grow > 0.5 ? 1 : 0, easeOut(o.open ? 600 : 760));
  const seen = ui.spring(`${key}.seen`, o.open && grow > 0.25 ? 1 : 0, easeOut(o.open ? 380 : 900));
  prev.go = go;
  prev.grow = grow;
  const st = ui.state(`${key}.mplace`, () => ({ x: 0, y: 0, h: 0 }));
  if (!o.open && go < 0.01 && grow < 0.01) return 0;
  const pad = o.padding ?? 20;
  const innerW = o.width - 2 * pad;
  const contentH = ui.measure(() => o.content(0, 0, innerW));
  const clear = clearArea(ui.width, ui.height);
  const h = Math.min(contentH + 2 * pad, Math.min(o.maxHeight ?? Infinity, clear.h - 20));
  const a = o.anchor, mg = 10, gap = 10;
  if (o.open) {
    // Its side in line with the control's nearer one; over the control, corner on corner, or under
    // it (above, without room).
    const right = m.align === 'right' || a.x + a.w / 2 > ui.width / 2;
    const x = right ? a.x + a.w - o.width : a.x;
    let y: number;
    if (m.place === 'below') {
      y = a.y + a.h + gap;
      if (y + h > clear.y + clear.h - mg) y = a.y - gap - h;
    } else y = a.y + h > clear.y + clear.h - mg ? a.y + a.h - h : a.y;
    st.x = Math.max(clear.x + mg, Math.min(clear.x + clear.w - o.width - mg, x));
    st.y = Math.max(clear.y + mg, Math.min(clear.y + clear.h - h - mg, y));
    st.h = h;
  }
  const k = Math.max(0, grow);
  const ccx = mix(a.x + a.w / 2, st.x + o.width / 2, go), ccy = mix(a.y + a.h / 2, st.y + st.h / 2, go);
  const fw = Math.max(a.w * 0.9, mix(a.w, o.width, grow)), fh = Math.max(a.h * 0.9, mix(a.h, st.h, grow));
  const fx = ccx - fw / 2, fy = ccy - fh / 2;
  const frame = { x: fx, y: fy, w: fw, h: fh };
  const radius = Math.min(mix(m.radius, 26, Math.min(1, k)), fw / 2, fh / 2);
  const panelTint: C = o.look.night ? [0.1, 0.1, 0.11, 0.35] : [1, 1, 1, 0.45];
  const tk = Math.min(1, k);
  ui.glass(key, frame, radius, 'regular', o.look.night, { tint: [panelTint[0], panelTint[1], panelTint[2], panelTint[3] * tk] });

  // The control's glyph travels in the middle of the shape, blurring away as it opens.
  if (m.icon) {
    if (gone < 0.99) {
      ui.pushFx({ blur: 7 * gone, opacity: 1 - gone });
      ui.icon(`${key}.glyph`, m.icon, m.iconSize ?? 18, ccx, ccy, o.look.night ? [1, 1, 1, 0.92] : [0, 0, 0, 0.82]);
      ui.popFx();
    }
  }

  // A press anywhere else closes it.
  if (o.open) ui.region({ id: `${key}.outside`, x: 0, y: 0, w: ui.width, h: ui.height, onDown: () => o.onClose(), onWheel: () => true });
  if (seen > 0.01) {
    // The content travels with the shape, centred in it, and is uncovered as it opens.
    const cx = ccx - o.width / 2, cy = ccy - st.h / 2;
    const live = o.open && k > 0.6;
    if (live) ui.region({ id: `${key}.body`, ...frame, onDown: () => true });
    let offset = 0;
    const scroll = () => (offset = scroller(ui, key, { x: st.x, y: st.y, w: o.width, h: st.h }, contentH + 2 * pad).offset);
    if (live) scroll();
    else withoutRegions(ui, scroll);
    ui.pushClip({ x: fx, y: fy + 2, w: fw, h: fh - 4 });
    ui.pushFx({ blur: 9 * (1 - seen), opacity: seen });
    ui.pushScroll(`${key}.scroll`);
    if (live) o.content(cx + pad, cy + pad - offset, innerW);
    else withoutRegions(ui, () => o.content(cx + pad, cy + pad - offset, innerW));
    ui.popScroll();
    ui.popFx();
    ui.popClip();
  }
  ui.wantsFrame ||= !o.open || go < 0.999 || grow < 0.999;
  return Math.max(go, grow, 0.001);
}

/** A critically damped spring: eases out to rest, with no overshoot. */
const easeOut = (stiffness: number) => ({ stiffness, damping: 2 * Math.sqrt(stiffness) });

/** Draws without taking any pointer: for content still on its way in or out. */
function withoutRegions(ui: UI, fn: () => void) {
  const n = ui.regions.length;
  fn();
  ui.regions.length = n;
}

export interface DialogOpts {
  open: boolean;
  title: string;
  message?: string;
  look: Look;
  width?: number;
  onClose: () => void;
  buttons: { label: string; role: 'primary' | 'destructive' | 'cancel'; onClick: () => void }[];
  /** Extra content under the message; returns its height. */
  content?: (x: number, y: number, w: number) => number;
}

/** A glass card in the middle of a dimmed screen. */
export function dialog(ui: UI, key: string, o: DialogOpts) {
  const shown = ui.spring(`${key}.shown`, o.open ? 1 : 0, { stiffness: 480, damping: 34 });
  if (!o.open && shown < 0.02) return;
  const clear = clearArea(ui.width, ui.height);
  const width = Math.min(o.width ?? 380, clear.w - 32);
  const pad = 22;
  const ink = panelInk(o.look);
  const body = (x: number, y: number, w: number) => {
    let cy = y;
    cy += ui.paragraph(`${key}.title`, o.title, SERIF(18, 700), x, cy, w, ink, 1.35) + 8;
    if (o.message) cy += ui.paragraph(`${key}.msg`, o.message, SANS(14), x, cy, w, alpha(ink, 0.7)) + 6;
    if (o.content) cy += o.content(x, cy + 6, w) + 14;
    cy += 6;
    // Buttons to the right.
    let bx = x + w;
    for (let i = o.buttons.length - 1; i >= 0; i--) {
      const b = o.buttons[i];
      const bw = button(ui, `${key}.btn${i}`, 0, 0, b.label, b.role, o.look, b.onClick, { dry: true });
      bx -= bw;
      button(ui, `${key}.btn${i}`, bx, cy, b.label, b.role, o.look, b.onClick);
      bx -= 8;
    }
    return cy + 40 - y;
  };
  const contentH = ui.measure(() => body(0, 0, width - 2 * pad));
  const h = Math.min(contentH + 2 * pad, clear.h - 40);
  ui.rect(`${key}.dim`, { x: 0, y: 0, w: ui.width, h: ui.height }, 0, { fill: [0, 0, 0, 0.3 * Math.min(1, shown)] });
  if (o.open) ui.region({ id: `${key}.backdrop`, x: 0, y: 0, w: ui.width, h: ui.height, onClick: (p) => !p.moved && o.onClose(), onWheel: () => true });
  const k = 0.92 + 0.08 * shown;
  const x = clear.x + (clear.w - width) / 2, y = clear.y + (clear.h - h) / 2;
  const frame = { x: x + (width * (1 - k)) / 2, y: y + (h * (1 - k)) / 2, w: width * k, h: h * k };
  ui.glass(key, frame, 28 * k, 'regular', o.look.night, { strength: Math.min(1, shown), tint: o.look.night ? [0.1, 0.1, 0.11, 0.45] : [1, 1, 1, 0.55] });
  if (shown < 0.6) {
    ui.wantsFrame = true;
    return;
  }
  ui.region({ id: `${key}.card`, ...frame, onDown: () => true });
  const { offset } = scroller(ui, key, { x, y, w: width, h }, contentH + 2 * pad);
  ui.pushClip({ x, y, w: width, h });
  ui.pushScroll(`${key}.scroll`);
  body(x + pad, y + pad - offset, width - 2 * pad);
  ui.popScroll();
  ui.popClip();
}
