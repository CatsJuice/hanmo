// An immediate-mode interface on the compositor: every frame the screens describe what they show
// (drawing operations) and where they listen (regions), from their state. Pointer events go to
// the topmost region under the pointer, which keeps them until the pointer lifts.
import type { GlassStyle, RectStyle, SpriteStyle } from '@hanmo/render';
import { host } from '../host';
import type { Compositor, Drawable, Op, Rect } from './compositor';
import type { Sprite, TextStyle } from './sprites';

export interface PEvent {
  /** CSS px in the page. */
  x: number;
  y: number;
  /** Where the pointer went down. */
  startX: number;
  startY: number;
  e: PointerEvent;
  /** Moved past the slop since going down. */
  moved: boolean;
}

export interface Region extends Rect {
  id: string;
  clip?: Rect | null;
  /** A CSS cursor, or one picked for the pointer (a pen may want none). */
  cursor?: string | ((e: PointerEvent) => string);
  circle?: boolean;
  /** Takes a press; return false to let regions below have it. */
  onDown?: (p: PEvent) => boolean | void;
  onMove?: (p: PEvent) => void;
  onUp?: (p: PEvent) => void;
  onCancel?: (p: PEvent) => void;
  onClick?: (p: PEvent) => void;
  /** The pointer moving over it with nothing pressed; null when it leaves. */
  onHover?: (p: PEvent | null) => void;
  onWheel?: (e: WheelEvent, x: number, y: number) => boolean | void;
  onContext?: (p: PEvent) => void;
  /**
   * Once a press here moves past the slop, it goes to this region (a scroll view) instead. Inside
   * `pushScroll`, whatever only takes clicks gets this by itself.
   */
  handOff?: string;
  /** For what tracks the pointer itself, sideways: only a press that sets off up or down is handed
   *  to the scroll view it lies in. */
  handOffAxis?: 'y';
  /** With a mouse, a press that moves starts a drag (touch: after a long press). */
  onDragStart?: (p: PEvent) => boolean;
}

interface Spring {
  value: number;
  velocity: number;
  target: number;
}

interface Capture {
  region: string;
  startX: number;
  startY: number;
  moved: boolean;
  dragging: boolean;
  downTime: number;
  longPress: number;
  down: PointerEvent;
}

export interface TextFieldState {
  id: string;
  value: string;
  onChange: (v: string) => void;
  onSubmit?: () => void;
  rect: Rect;
  style: TextStyle;
}

export class UI {
  ops: Op[] = [];
  regions: Region[] = [];
  /** Set while a builder only measures: nothing is emitted. */
  measuring = 0;
  t = 0;
  dt = 1 / 60;
  width = 0;
  height = 0;
  /** Asked for when something is still moving. */
  wantsFrame = false;
  hover: string | null = null;
  focus: string | null = null;
  private clips: Rect[] = [];
  private scrolls: string[] = [];
  private fxs: { blur: number; opacity: number }[] = [];
  private springs = new Map<string, Spring>();
  private seenSprings = new Set<string>();
  private captures = new Map<number, Capture>();
  private lastRegions: Region[] = [];
  private input: HTMLInputElement;
  private field: TextFieldState | null = null;
  private caretT = 0;
  /** Asks the app for a frame. */
  onInvalidate: () => void = () => {};

  constructor(readonly gfx: Compositor) {
    this.input = document.createElement('input');
    this.input.className = 'text-bridge';
    this.input.setAttribute('autocomplete', 'off');
    this.input.setAttribute('autocorrect', 'off');
    this.input.spellcheck = false;
    document.body.appendChild(this.input);
    const sync = () => {
      if (!this.field) return;
      this.field.onChange(this.input.value);
      this.caretT = this.t;
      this.onInvalidate();
    };
    this.input.addEventListener('input', sync);
    this.input.addEventListener('compositionupdate', sync);
    this.input.addEventListener('keydown', (e) => {
      if (e.key === 'Enter' && !e.isComposing) {
        this.field?.onSubmit?.();
        this.blur();
      } else if (e.key === 'Escape') {
        this.blur();
      }
      // Selection moves need a redraw.
      setTimeout(() => {
        this.caretT = this.t;
        this.onInvalidate();
      });
    });
    this.input.addEventListener('blur', () => {
      if (this.focus) {
        this.focus = null;
        this.field = null;
        this.onInvalidate();
      }
    });
    document.addEventListener('selectionchange', () => this.field && this.onInvalidate());
  }

  get sprites() {
    return this.gfx.sprites;
  }

  // MARK: Frames

  begin(t: number, width: number, height: number) {
    // A long gap means the loop sat idle until something woke it, not that a frame took that
    // long: animations starting now begin from their first frame instead of jumping ahead.
    const gap = this.t ? t - this.t : 0;
    this.dt = gap > 0.04 || gap <= 0 ? 1 / 60 : Math.max(0.001, gap);
    this.t = t;
    this.width = width;
    this.height = height;
    this.ops = [];
    this.regions = [];
    this.clips = [];
    this.scrolls = [];
    this.fxs = [];
    this.wantsFrame = false;
    this.seenSprings.clear();
  }

  end() {
    for (const k of this.springs.keys()) if (!this.seenSprings.has(k)) this.springs.delete(k);
    this.lastRegions = this.regions;
    // Keep the text field's stand-in where the field is.
    if (this.field && this.focus) {
      const r = this.field.rect;
      Object.assign(this.input.style, { left: `${r.x}px`, top: `${r.y}px`, width: `${r.w}px`, height: `${r.h}px` });
      // The caret blinks.
      this.wantsFrame = true;
    }
  }

  // MARK: Emitting

  get clip(): Rect | null {
    return this.clips.length ? this.clips[this.clips.length - 1] : null;
  }

  pushClip(r: Rect) {
    const c = this.clip;
    if (c) {
      const x0 = Math.max(r.x, c.x), y0 = Math.max(r.y, c.y), x1 = Math.min(r.x + r.w, c.x + c.w), y1 = Math.min(r.y + r.h, c.y + c.h);
      this.clips.push({ x: x0, y: y0, w: Math.max(0, x1 - x0), h: Math.max(0, y1 - y0) });
    } else {
      this.clips.push(r);
    }
  }

  popClip() {
    this.clips.pop();
  }

  /**
   * What is laid out until `popScroll` scrolls in the region `id`: a finger put down on a button
   * or a card there and moved scrolls the view, as one put down between them does.
   */
  pushScroll(id: string) {
    this.scrolls.push(id);
  }

  popScroll() {
    this.scrolls.pop();
  }

  /**
   * Blurs (sigma, CSS px; rectangles get soft edges) and fades what is drawn until `popFx`, on top
   * of any effect already pushed. Glass (a slider's knob) only fades.
   */
  pushFx(fx: { blur?: number; opacity?: number }) {
    const top = this.fxs[this.fxs.length - 1];
    this.fxs.push({ blur: Math.hypot(top?.blur ?? 0, fx.blur ?? 0), opacity: (top?.opacity ?? 1) * (fx.opacity ?? 1) });
  }

  popFx() {
    this.fxs.pop();
  }

  op(op: Op) {
    if (this.measuring) return;
    if (this.clip && !op.clip) op.clip = this.clip;
    const fx = this.fxs[this.fxs.length - 1];
    if (fx && (op.kind === 'sprite' || op.kind === 'texture')) {
      const blur = Math.hypot(op.style.blur ?? 0, fx.blur);
      op.style = { ...op.style, opacity: (op.style.opacity ?? 1) * fx.opacity, blur: blur > 0.05 ? blur : undefined };
    } else if (fx && op.kind === 'rect') {
      const blur = Math.hypot(op.style.blur ?? 0, fx.blur);
      op.style = { ...op.style, opacity: (op.style.opacity ?? 1) * fx.opacity, blur: blur > 0.05 ? blur : undefined };
    } else if (fx && op.kind === 'desk') {
      op.opacity = (op.opacity ?? 1) * fx.opacity;
      const blur = Math.hypot(op.blur ?? 0, fx.blur);
      op.blur = blur > 0.05 ? blur : undefined;
    } else if (fx && op.kind === 'glass') {
      op.strength = (op.strength ?? 1) * fx.opacity;
    }
    this.ops.push(op);
  }

  rect(key: string, rect: Rect, radius: number, style: RectStyle) {
    this.op({ kind: 'rect', key, rect, radius, style });
  }

  sprite(key: string, sprite: Sprite, x: number, y: number, style: SpriteStyle = {}, scale = 1) {
    const w = sprite.w * scale, h = sprite.h * scale;
    this.op({ kind: 'sprite', key, sprite, rect: { x: x - sprite.pad * scale, y: y - sprite.pad * scale, w, h }, style });
  }

  /** Draws a sprite stretched into `rect` (its padding outside). */
  spriteIn(key: string, sprite: Sprite, rect: Rect, style: SpriteStyle = {}) {
    const inner = { w: sprite.w - 2 * sprite.pad, h: sprite.h - 2 * sprite.pad };
    const kx = rect.w / Math.max(inner.w, 1e-3), ky = rect.h / Math.max(inner.h, 1e-3);
    this.op({ kind: 'sprite', key, sprite, rect: { x: rect.x - sprite.pad * kx, y: rect.y - sprite.pad * ky, w: sprite.w * kx, h: sprite.h * ky }, style });
  }

  /**
   * Lettering with its top left at `x`, `y` (the top of the line box). `align` places it against
   * `x` instead. Returns the width.
   */
  text(key: string, str: string, style: TextStyle, x: number, y: number, color: [number, number, number, number], opts: { align?: 'left' | 'center' | 'right'; maxWidth?: number; opacity?: number } = {}) {
    if (!str) return 0;
    let s = str;
    let sp = this.sprites.text(s, style);
    if (opts.maxWidth && sp.advance > opts.maxWidth) {
      // Cut it short with an ellipsis, without splitting a surrogate pair (e.g. CJK Ext B–I or emoji).
      const chars = Array.from(str);
      let lo = 0, hi = chars.length;
      while (lo < hi) {
        const mid = (lo + hi + 1) >> 1;
        if (this.sprites.measure(chars.slice(0, mid).join('') + '…', style).width <= opts.maxWidth) lo = mid;
        else hi = mid - 1;
      }
      s = chars.slice(0, lo).join('') + '…';
      sp = this.sprites.text(s, style);
    }
    const ax = opts.align === 'center' ? x - sp.advance / 2 : opts.align === 'right' ? x - sp.advance : x;
    if (!this.measuring) {
      const o = opts.opacity ?? 1;
      this.sprite(key, sp, ax, y, { tint: [color[0] * color[3], color[1] * color[3], color[2] * color[3], color[3]], opacity: o });
    }
    return sp.advance;
  }

  /** Wraps `str` to `width`, one line per entry. */
  wrap(str: string, style: TextStyle, width: number) {
    const lines: string[] = [];
    let line = '';
    for (const ch of str) {
      const next = line + ch;
      if (line && this.sprites.measure(next, style).width > width) {
        // Keep closing punctuation with the line before it.
        if ('，。、；：！？）」』'.includes(ch)) {
          lines.push(next);
          line = '';
          continue;
        }
        lines.push(line);
        line = ch;
      } else {
        line = next;
      }
    }
    if (line) lines.push(line);
    return lines;
  }

  /** A paragraph; returns its height. */
  paragraph(key: string, str: string, style: TextStyle, x: number, y: number, width: number, color: [number, number, number, number], lineHeight = 1.5) {
    const lines = this.wrap(str, style, width);
    const lh = style.size * lineHeight;
    lines.forEach((l, i) => this.text(`${key}.${i}`, l, style, x, y + i * lh + (lh - style.size * 1.15) / 2, color));
    return lines.length * lh;
  }

  icon(key: string, name: string, size: number, cx: number, cy: number, color: [number, number, number, number], weight = 2) {
    const sp = this.sprites.icon(name, size, weight);
    this.sprite(key, sp, cx - size / 2, cy - size / 2, { tint: [color[0] * color[3], color[1] * color[3], color[2] * color[3], color[3]] });
  }

  glass(
    key: string,
    rect: Rect,
    radius: number,
    style: GlassStyle,
    night: boolean,
    extra: { tint?: [number, number, number, number]; press?: { amount: number; x: number; y: number }; strength?: number; blur?: number; frost?: number; solid?: number; knobShadow?: boolean; fuse?: boolean } = {},
  ) {
    this.op({ kind: 'glass', key, rect, radius, style, night, ...extra });
  }

  custom(key: string, rect: Rect, bounds: Rect, drawable: Drawable, sig = '') {
    this.op({ kind: 'custom', key, rect, bounds, drawable, sig });
  }

  region(r: Region) {
    if (this.measuring) return;
    if (this.clip && r.clip === undefined) r.clip = this.clip;
    const scroll = this.scrolls[this.scrolls.length - 1];
    if (scroll && r.handOff === undefined && r.id !== scroll && (r.handOffAxis || (!r.onDown && !r.onMove && !r.onDragStart))) r.handOff = scroll;
    this.regions.push(r);
  }

  /** Runs `fn` without emitting anything, for its measurements. */
  measure<T>(fn: () => T): T {
    this.measuring++;
    try {
      return fn();
    } finally {
      this.measuring--;
    }
  }

  // MARK: State

  private memo = new Map<string, unknown>();

  /** A little state that lives as long as the interface, kept under `key`. */
  state<T extends object>(key: string, init: () => T): T {
    let v = this.memo.get(key) as T | undefined;
    if (!v) {
      v = init();
      this.memo.set(key, v);
    }
    return v;
  }

  forget(prefix: string) {
    for (const [k, v] of this.memo) {
      if (k.startsWith(prefix)) {
        (v as { dispose?: () => void } | null)?.dispose?.();
        this.memo.delete(k);
      }
    }
  }

  // MARK: Motion

  /** A value that springs towards `target`. */
  spring(id: string, target: number, opts: { stiffness?: number; damping?: number; initial?: number } = {}) {
    this.seenSprings.add(id);
    let s = this.springs.get(id);
    if (!s) {
      s = { value: opts.initial ?? target, velocity: 0, target };
      this.springs.set(id, s);
    }
    s.target = target;
    if (this.measuring) return s.value;
    const k = opts.stiffness ?? 380, c = opts.damping ?? 30;
    let left = this.dt;
    while (left > 0) {
      const h = Math.min(left, 1 / 240);
      const a = -k * (s.value - s.target) - c * s.velocity;
      s.velocity += a * h;
      s.value += s.velocity * h;
      left -= h;
    }
    if (Math.abs(s.value - s.target) < 0.0005 && Math.abs(s.velocity) < 0.005) {
      s.value = s.target;
      s.velocity = 0;
    } else {
      this.wantsFrame = true;
    }
    return s.value;
  }

  /** Puts a spring where it is going, at once. */
  settle(id: string, value: number) {
    const s = this.springs.get(id);
    if (s) {
      s.value = value;
      s.target = value;
      s.velocity = 0;
    }
  }

  // MARK: Text fields

  /** Shows the field as focused and routes typing into it. */
  focusField(f: TextFieldState) {
    this.focus = f.id;
    this.field = f;
    const r = f.rect;
    Object.assign(this.input.style, { left: `${r.x}px`, top: `${r.y}px`, width: `${r.w}px`, height: `${r.h}px` });
    this.input.value = f.value;
    this.input.focus({ preventScroll: true });
    const n = f.value.length;
    this.input.setSelectionRange(n, n);
    this.caretT = this.t;
    this.onInvalidate();
  }

  /** Keeps the routing current while a focused field is drawn (its handlers change each frame). */
  updateField(f: TextFieldState) {
    if (this.focus !== f.id) return;
    this.field = f;
    if (this.input.value !== f.value) this.input.value = f.value;
  }

  blur() {
    if (!this.focus) return;
    this.focus = null;
    this.field = null;
    this.input.blur();
    this.onInvalidate();
  }

  get selection() {
    return { start: this.input.selectionStart ?? 0, end: this.input.selectionEnd ?? 0 };
  }

  get caretOn() {
    return Math.floor((this.t - this.caretT) * 1.9) % 2 === 0;
  }

  // MARK: Pointer routing

  private hit(x: number, y: number, skip?: (r: Region) => boolean): Region | null {
    for (let i = this.lastRegions.length - 1; i >= 0; i--) {
      const r = this.lastRegions[i];
      if (skip?.(r)) continue;
      if (r.clip && (x < r.clip.x || y < r.clip.y || x > r.clip.x + r.clip.w || y > r.clip.y + r.clip.h)) continue;
      if (r.circle) {
        const cx = r.x + r.w / 2, cy = r.y + r.h / 2;
        if (Math.hypot(x - cx, y - cy) <= r.w / 2) return r;
        continue;
      }
      if (x >= r.x && y >= r.y && x <= r.x + r.w && y <= r.y + r.h) return r;
    }
    return null;
  }

  private find(id: string) {
    return this.lastRegions.find((r) => r.id === id) ?? null;
  }

  private pev(e: PointerEvent, c?: Capture): PEvent {
    return { x: e.clientX, y: e.clientY, startX: c?.startX ?? e.clientX, startY: c?.startY ?? e.clientY, e, moved: c?.moved ?? false };
  }

  pointerDown(e: PointerEvent) {
    if (this.focus && !(e.target instanceof HTMLInputElement)) {
      // A press outside the field ends typing (the field's own region focuses it again).
      const f = this.field;
      if (!f || !(e.clientX >= f.rect.x && e.clientX <= f.rect.x + f.rect.w && e.clientY >= f.rect.y && e.clientY <= f.rect.y + f.rect.h)) this.blur();
    }
    let region = this.hit(e.clientX, e.clientY);
    const tried = new Set<string>();
    while (region) {
      const c: Capture = {
        region: region.id,
        startX: e.clientX,
        startY: e.clientY,
        moved: false,
        dragging: false,
        downTime: this.t,
        longPress: 0,
        down: e,
      };
      if (e.button === 2 && region.onContext) {
        region.onContext(this.pev(e, c));
        this.onInvalidate();
        return;
      }
      const took = region.onDown?.(this.pev(e, c));
      if (took !== false) {
        this.captures.set(e.pointerId, c);
        if (region.onDragStart && e.pointerType !== 'mouse') {
          // Touch and pen drags start with a long press, so swiping scrolls instead.
          c.longPress = window.setTimeout(() => {
            const r = this.find(c.region);
            if (!c.moved && r?.onDragStart?.(this.pev(e, c))) {
              c.dragging = true;
              host.haptic();
            }
            this.onInvalidate();
          }, 380);
        }
        this.onInvalidate();
        return;
      }
      tried.add(region.id);
      region = this.hit(e.clientX, e.clientY, (r) => tried.has(r.id));
    }
  }

  pointerMove(e: PointerEvent) {
    let c = this.captures.get(e.pointerId);
    // A mouse back with its button up: it was let go where we never heard of it.
    const bit = c && e.pointerType === 'mouse' ? ([1, 4, 2][c.down.button] ?? 0) : 0;
    if (c && bit && (e.buttons & bit) === 0) {
      this.pointerUp(e, true);
      c = undefined;
    }
    if (!c) {
      if (e.pointerType === 'touch') return;
      const r = this.hit(e.clientX, e.clientY);
      const id = r?.id ?? null;
      if (id !== this.hover) {
        const prev = this.hover ? this.find(this.hover) : null;
        prev?.onHover?.(null);
        this.hover = id;
        this.onInvalidate();
      }
      if (r?.onHover) {
        r.onHover(this.pev(e));
        this.onInvalidate();
      }
      const cursor = r?.cursor;
      this.gfx.canvas.style.cursor = (typeof cursor === 'function' ? cursor(e) : cursor) ?? 'default';
      return;
    }
    const region = this.find(c.region);
    const slop = e.pointerType === 'mouse' ? 5 : 8;
    if (!c.moved && Math.hypot(e.clientX - c.startX, e.clientY - c.startY) > slop) {
      c.moved = true;
      clearTimeout(c.longPress);
      if (region?.onDragStart && e.pointerType === 'mouse' && !c.dragging) {
        c.dragging = region.onDragStart(this.pev(c.down, c));
      }
      const along = !region?.handOffAxis || Math.abs(e.clientY - c.startY) > Math.abs(e.clientX - c.startX);
      if (!c.dragging && region?.handOff && along) {
        // A drag that is a scroll: the scroll view takes over.
        const to = this.find(region.handOff);
        if (to) {
          region.onCancel?.(this.pev(e, c));
          c.region = to.id;
          to.onDown?.(this.pev(c.down, c));
        }
      }
    }
    this.find(c.region)?.onMove?.(this.pev(e, c));
    this.onInvalidate();
  }

  pointerUp(e: PointerEvent, cancelled = false) {
    const c = this.captures.get(e.pointerId);
    if (!c) return;
    clearTimeout(c.longPress);
    this.captures.delete(e.pointerId);
    const region = this.find(c.region);
    const p = this.pev(e, c);
    if (cancelled) region?.onCancel?.(p);
    else {
      region?.onUp?.(p);
      if (!c.moved && region?.onClick) {
        const over = this.hit(e.clientX, e.clientY);
        if (over?.id === region.id) region.onClick(p);
      }
    }
    this.onInvalidate();
  }

  pointerLeave(e: PointerEvent) {
    if (this.captures.has(e.pointerId)) return;
    if (this.hover) {
      this.find(this.hover)?.onHover?.(null);
      this.hover = null;
      this.onInvalidate();
    }
  }

  wheel(e: WheelEvent) {
    const tried = new Set<string>();
    let r = this.hit(e.clientX, e.clientY, (x) => !x.onWheel);
    while (r) {
      if (r.onWheel?.(e, e.clientX, e.clientY) !== false) {
        this.onInvalidate();
        return true;
      }
      tried.add(r.id);
      r = this.hit(e.clientX, e.clientY, (x) => !x.onWheel || tried.has(x.id));
    }
    return false;
  }

  /** True while pointer `id` holds a press. */
  holds(id: number) {
    return this.captures.has(id);
  }

  /** Ends every press held, as cancelled (the window lost focus). */
  cancelAll() {
    for (const c of [...this.captures.values()]) this.pointerUp(c.down, true);
  }

  /** True while a press is held on region `id`. */
  pressing(id: string) {
    for (const c of this.captures.values()) if (c.region === id) return c;
    return null;
  }

  get pointersDown() {
    return this.captures.size;
  }
}
