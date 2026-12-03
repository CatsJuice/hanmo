// Controls drawn on the canvas: glass buttons and pills, and what goes inside a glass panel
// (sliders, chips, steppers, rows, menu items, text fields), plus popovers and dialogs.
import type { Rect } from './compositor';
import type { TextStyle } from './sprites';
import type { PEvent, UI } from './ui';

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
}

/** A round glass control that swells under the pointer and lights up where it is pressed. */
export function glassButton(ui: UI, key: string, o: GlassButtonOpts) {
  const size = o.size ?? 44;
  const hovered = ui.hover === key && !o.disabled;
  const press = ui.pressing(key);
  const pressed = !!press && !o.disabled;
  const scale = ui.spring(`${key}.scale`, pressed ? 1.12 : hovered ? 1.05 : 1, { stiffness: 520, damping: 26 });
  const light = ui.spring(`${key}.press`, pressed ? 1 : 0, { stiffness: 300, damping: 30 });
  const finger = ui.state(`${key}.finger`, () => ({ x: o.x + size / 2, y: o.y + size / 2 }));
  const s = size * scale;
  const cx = o.x + size / 2, cy = o.y + size / 2;
  const r = { x: cx - s / 2, y: cy - s / 2, w: s, h: s };
  const active = ui.spring(`${key}.active`, o.active ? 1 : 0);
  ui.glass(key, r, s / 2, 'regular', o.look.night, {
    press: light > 0.002 ? { amount: light, x: finger.x, y: finger.y } : undefined,
    tint: active > 0.01 ? (o.look.night ? [1, 1, 1, 0.16 * active] : [1, 1, 1, 0.5 * active]) : undefined,
  });
  const filled = ui.spring(`${key}.filled`, o.filled ? 1 : 0, { stiffness: 500, damping: 40 });
  if (filled > 0.01) ui.rect(`${key}.fill`, r, s / 2, { fill: o.look.night ? [0.95, 0.95, 0.95, 0.9 * filled] : [0.1, 0.1, 0.11, 0.86 * filled] });
  const plain: C = o.look.night ? [1, 1, 1, 0.92] : [0, 0, 0, 0.82];
  const inverse: C = o.look.night ? [0.1, 0.1, 0.11, 1] : [1, 1, 1, 1];
  const ink = filled > 0.5 ? inverse : plain;
  ui.icon(`${key}.icon`, o.icon, Math.round((size >= 40 ? 20 : 17) * scale), cx, cy, alpha(ink, o.disabled ? 0.35 : 1), 2.1);
  ui.region({
    id: key,
    x: o.x,
    y: o.y,
    w: size,
    h: size,
    circle: true,
    cursor: o.disabled ? 'default' : 'pointer',
    onDown: (p) => {
      if (o.disabled) return true;
      finger.x = p.x;
      finger.y = p.y;
      return true;
    },
    onMove: (p) => {
      finger.x = p.x;
      finger.y = p.y;
    },
    onClick: (p) => !o.disabled && o.onClick?.(p),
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
  const hovered = ui.hover === key && !o.disabled;
  const pressed = !!ui.pressing(key) && !o.disabled;
  const scale = ui.spring(`${key}.scale`, pressed ? 1.06 : hovered ? 1.03 : 1, { stiffness: 520, damping: 26 });
  const light = ui.spring(`${key}.press`, pressed ? 1 : 0, { stiffness: 300, damping: 30 });
  const finger = ui.state(`${key}.finger`, () => ({ x: o.x, y: o.y }));
  const cx = o.x + w / 2, cy = o.y + h / 2;
  const sw = w * scale, sh = h * scale;
  ui.glass(key, { x: cx - sw / 2, y: cy - sh / 2, w: sw, h: sh }, sh / 2, 'regular', o.look.night, {
    press: light > 0.002 ? { amount: light, x: finger.x, y: finger.y } : undefined,
  });
  const ink = alpha(o.look.night ? [1, 1, 1, 0.92] : [0, 0, 0, 0.85], o.disabled ? 0.4 : 1);
  ui.icon(`${key}.icon`, o.icon, icon, o.x + padL + icon / 2, cy, ink, 2.2);
  ui.text(`${key}.label`, o.label, style, o.x + padL + icon + gap, cy - 11, ink);
  ui.region({
    id: key,
    x: o.x,
    y: o.y,
    w,
    h,
    cursor: o.disabled ? 'default' : 'pointer',
    onDown: (p) => {
      finger.x = p.x;
      finger.y = p.y;
    },
    onMove: (p) => {
      finger.x = p.x;
      finger.y = p.y;
    },
    onClick: (p) => !o.disabled && o.onClick?.(p),
  });
  return w;
}

// MARK: Inside panels

/** Lettering colours inside a glass panel. */
export const panelInk = (look: Look): C => (look.night ? [0.95, 0.95, 0.95, 1] : [0.11, 0.11, 0.12, 1]);

export function sectionTitle(ui: UI, key: string, title: string, x: number, y: number, look: Look) {
  ui.text(key, title, SERIF(13, 600), x, y, alpha(panelInk(look), 0.6));
  return 18;
}

export function note(ui: UI, key: string, str: string, x: number, y: number, w: number, look: Look) {
  return ui.paragraph(key, str, SANS(12), x, y, w, alpha(panelInk(look), 0.6));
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

/** Words at each end and a track with a knob between them. Height 28. */
export function slider(ui: UI, key: string, o: SliderOpts) {
  const ink = panelInk(o.look);
  const style = SERIF(13);
  const lw = o.left ? ui.sprites.measure(o.left, style).width : 0;
  const rw = o.right ? ui.sprites.measure(o.right, style).width : 0;
  const h = 28, cy = o.y + h / 2;
  ui.text(`${key}.l`, o.left, style, o.x, cy - 9, ink);
  ui.text(`${key}.r`, o.right, style, o.x + o.w - rw, cy - 9, ink);
  const tx = o.x + lw + 14, tw = o.w - lw - rw - 28;
  const min = o.min ?? 0, max = o.max ?? 1;
  const f = Math.min(1, Math.max(0, (o.value - min) / (max - min)));
  ui.rect(`${key}.track`, { x: tx, y: cy - 2, w: tw, h: 4 }, 2, { fill: alpha(ink, 0.16) });
  ui.rect(`${key}.fill`, { x: tx, y: cy - 2, w: tw * f, h: 4 }, 2, { fill: alpha(ink, 0.75) });
  const held = !!ui.pressing(key);
  const k = ui.spring(`${key}.knob`, held ? 1.15 : ui.hover === key ? 1.05 : 1, { stiffness: 600, damping: 30 });
  const kr = 11 * k;
  ui.rect(`${key}.knob`, { x: tx + tw * f - kr, y: cy - kr, w: 2 * kr, h: 2 * kr }, kr, {
    fill: [1, 1, 1, 1],
    stroke: [0, 0, 0, 0.06],
    strokeWidth: 0.5,
    shadow: { dx: 0, dy: 2, blur: 4, color: [0, 0, 0, 0.22] },
  });
  const set = (p: PEvent) => o.onChange(min + Math.min(1, Math.max(0, (p.x - tx) / tw)) * (max - min));
  ui.region({ id: key, x: tx - 12, y: o.y, w: tw + 24, h, cursor: 'pointer', onDown: set, onMove: set });
  return h;
}

/** A line with a switch at its end. Returns its height (44). */
/**
 * A line with a switch at its end, after the Liquid Glass switch of iOS 26/27: at rest a white
 * capsule on a coloured track; held, the knob swells into a clear glass lens the track shows
 * through, can be slid across, stretches as it moves, and settles back to white when let go.
 * Returns its height (44).
 */
export function toggle(ui: UI, key: string, x: number, y: number, w: number, label: string, on: boolean, look: Look, onChange: (v: boolean) => void, disabled = false) {
  const ink = panelInk(look);
  const h = 44;
  ui.text(`${key}.tx`, label, SANS(15), x, y + h / 2 - 10, alpha(ink, disabled ? 0.4 : 1));

  // Track 64 x 28 with a 38 x 24 capsule inside it, as on iOS.
  const tw = 64, th = 28, tx = x + w - tw, ty = y + (h - th) / 2;
  const kw0 = 38, kh0 = 24, inset = 2;
  const travel = tw - kw0 - 2 * inset;
  const st = ui.state(`${key}.hold`, () => ({ held: false, from: 0, at: null as number | null, lastK: on ? 1 : 0 }));

  const press = ui.spring(`${key}.press`, st.held && !disabled ? 1 : 0, { stiffness: 380, damping: 26 });
  // Where the knob is, 0 (off) to 1 (on): under the finger while it is slid, springing home after.
  const k = ui.spring(`${key}.k`, st.at ?? (on ? 1 : 0), st.at !== null ? { stiffness: 1400, damping: 60 } : { stiffness: 420, damping: 30 });
  const speed = (k - st.lastK) / Math.max(ui.dt, 1 / 240);
  st.lastK = k;

  // The track takes on the colour of the side the knob is nearest.
  const offFill: C = look.night ? [1, 1, 1, 0.16] : [0.47, 0.47, 0.5, 0.2];
  const onFill: C = [0.2, 0.78, 0.35, 1];
  const mix = (a: number, b: number) => a + (b - a) * k;
  ui.rect(`${key}.track`, { x: tx, y: ty, w: tw, h: th }, th / 2, {
    fill: [mix(offFill[0], onFill[0]), mix(offFill[1], onFill[1]), mix(offFill[2], onFill[2]), mix(offFill[3], onFill[3]) * (disabled ? 0.45 : 1)],
  });

  // Held, the knob grows past the track; moving, it stretches along the way it goes and thins.
  const stretch = Math.min(0.22, Math.abs(speed) * 0.018) * press;
  const grow = 1 + 0.45 * press;
  const kw = kw0 * grow * (1 + stretch), kh = kh0 * grow * (1 - stretch * 0.5);
  const cx = tx + inset + kw0 / 2 + k * travel, cy = ty + th / 2;
  const knob = { x: cx - kw / 2, y: cy - kh / 2, w: kw, h: kh };
  if (press < 0.995) {
    ui.rect(`${key}.knob`, knob, kh / 2, {
      fill: [1, 1, 1, disabled ? 0.7 : 1],
      opacity: 1 - press,
      shadow: { dx: 0, dy: 1.5, blur: 3.5, color: [0, 0, 0, 0.18] },
    });
  }
  if (press > 0.005) ui.glass(`${key}.lens`, knob, kh / 2, 'clear', look.night, { strength: press });

  const clamp = (v: number) => Math.min(1, Math.max(0, v));
  ui.region({
    id: key,
    x,
    y,
    w,
    h,
    cursor: disabled ? 'default' : 'pointer',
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
  ui.pushClip({ x: tx - 1, y: o.y, w: tw + 2, h });
  if (o.value) {
    if (focused) {
      const { start, end } = ui.selection;
      if (end > start) {
        const a = ui.sprites.measure(o.value.slice(0, start), o.style).width, b = ui.sprites.measure(o.value.slice(0, end), o.style).width;
        ui.rect(`${key}.sel`, { x: tx + a, y: ty, w: b - a, h: m.ascent + m.descent }, 2, { fill: [BLUE[0], BLUE[1], BLUE[2], 0.3] });
      }
    }
    ui.text(`${key}.v`, o.value, o.style, tx, ty, o.color);
  } else {
    ui.text(`${key}.ph`, o.placeholder, o.style, tx, ty, alpha(o.color, 0.45));
  }
  if (focused && ui.caretOn) {
    const cx = ui.sprites.measure(o.value.slice(0, ui.selection.end), o.style).width;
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
}

/** Scrolls content taller than its frame. Returns the offset to draw it at. */
function scroller(ui: UI, key: string, frame: Rect, contentH: number) {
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
export function popover(ui: UI, key: string, o: PopoverOpts) {
  const shown = ui.spring(`${key}.shown`, o.open ? 1 : 0, { stiffness: 520, damping: 34 });
  const st = ui.state(`${key}.place`, () => ({ x: 0, y: 0, h: 0 }));
  if (!o.open && shown < 0.02) return;
  const pad = o.padding ?? 20;
  const innerW = o.width - 2 * pad;
  const contentH = ui.measure(() => o.content(0, 0, innerW));
  const maxH = Math.min(o.maxHeight ?? Infinity, ui.height - 20);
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
      if (y + h > ui.height - m) y = a.y - h - m;
    }
    st.x = Math.max(m, Math.min(ui.width - o.width - m, x));
    st.y = Math.max(m, Math.min(ui.height - h - m, y));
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
    return;
  }
  ui.region({ id: `${key}.body`, ...frame, onDown: () => true });
  const inner = { x: st.x, y: st.y + pad * 0.5, w: o.width, h: st.h - pad };
  const { offset } = scroller(ui, key, { x: st.x, y: st.y, w: o.width, h: st.h }, contentH + 2 * pad);
  ui.pushClip({ x: st.x, y: st.y + 2, w: o.width, h: st.h - 4 });
  o.content(st.x + pad, st.y + pad - offset, innerW);
  ui.popClip();
  void inner;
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
  const width = Math.min(o.width ?? 380, ui.width - 32);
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
  const h = Math.min(contentH + 2 * pad, ui.height - 40);
  ui.rect(`${key}.dim`, { x: 0, y: 0, w: ui.width, h: ui.height }, 0, { fill: [0, 0, 0, 0.3 * Math.min(1, shown)] });
  if (o.open) ui.region({ id: `${key}.backdrop`, x: 0, y: 0, w: ui.width, h: ui.height, onClick: (p) => !p.moved && o.onClose(), onWheel: () => true });
  const k = 0.92 + 0.08 * shown;
  const x = ui.width / 2 - width / 2, y = ui.height / 2 - h / 2;
  const frame = { x: ui.width / 2 - (width * k) / 2, y: ui.height / 2 - (h * k) / 2, w: width * k, h: h * k };
  ui.glass(key, frame, 28 * k, 'regular', o.look.night, { strength: Math.min(1, shown), tint: o.look.night ? [0.1, 0.1, 0.11, 0.45] : [1, 1, 1, 0.55] });
  if (shown < 0.6) {
    ui.wantsFrame = true;
    return;
  }
  ui.region({ id: `${key}.card`, ...frame, onDown: () => true });
  const { offset } = scroller(ui, key, { x, y, w: width, h }, contentH + 2 * pad);
  ui.pushClip({ x, y, w: width, h });
  body(x + pad, y + pad - offset, width - 2 * pad);
  ui.popClip();
}
