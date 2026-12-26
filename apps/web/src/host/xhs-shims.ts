// What the app uses that the oldest WebView the 小红书 container runs on (Chrome 61) lacks. The
// build lowers the syntax; these stand in for the functions, each only where it is missing.
// Loaded before anything else (see main.xhs.ts).

const w = window as unknown as Record<string, unknown>;

// `globalThis` is read by name.
if (typeof w.globalThis === 'undefined') w.globalThis = window;

if (typeof w.queueMicrotask !== 'function') w.queueMicrotask = (f: () => void) => void Promise.resolve().then(f);

if (typeof Promise !== 'undefined' && typeof Promise.prototype.finally !== 'function') {
  Object.defineProperty(Promise.prototype, 'finally', {
    configurable: true,
    writable: true,
    value: function <T>(this: Promise<T>, onFinally?: (() => unknown) | null): Promise<T> {
      const P = (this.constructor as PromiseConstructor) || Promise;
      if (typeof onFinally !== 'function') return this.then(onFinally as undefined, onFinally as undefined);
      return this.then(
        (value) => P.resolve(onFinally()).then(() => value),
        (reason) =>
          P.resolve(onFinally()).then(() => {
            throw reason;
          }),
      );
    },
  });
}

if (typeof MediaQueryList !== 'undefined' && typeof MediaQueryList.prototype.addEventListener !== 'function') {
  MediaQueryList.prototype.addEventListener = function (this: MediaQueryList, type: string, listener: EventListenerOrEventListenerObject | null) {
    if (type === 'change' && typeof listener === 'function') this.addListener(listener as (ev: MediaQueryListEvent) => void);
  };
  MediaQueryList.prototype.removeEventListener = function (this: MediaQueryList, type: string, listener: EventListenerOrEventListenerObject | null) {
    if (type === 'change' && typeof listener === 'function') this.removeListener(listener as (ev: MediaQueryListEvent) => void);
  };
}

// Everything the app copies this way is plain data.
if (typeof w.structuredClone !== 'function') w.structuredClone = (v: unknown) => (v === undefined ? v : JSON.parse(JSON.stringify(v)));

if (typeof crypto !== 'undefined' && typeof crypto.randomUUID !== 'function') {
  (crypto as unknown as { randomUUID: () => string }).randomUUID = () => {
    const b = crypto.getRandomValues(new Uint8Array(16));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    const h = Array.from(b, (x) => (x + 0x100).toString(16).slice(1));
    return `${h.slice(0, 4).join('')}-${h.slice(4, 6).join('')}-${h.slice(6, 8).join('')}-${h.slice(8, 10).join('')}-${h.slice(10).join('')}`;
  };
}

const arrays = Array.prototype as unknown as Record<string, unknown>;
if (typeof arrays.flatMap !== 'function') {
  Object.defineProperty(Array.prototype, 'flatMap', {
    configurable: true,
    writable: true,
    value: function <T, U>(this: T[], f: (v: T, i: number, a: T[]) => U | U[], self?: unknown) {
      const out: U[] = [];
      this.forEach((v, i, a) => {
        const r = f.call(self, v, i, a);
        if (Array.isArray(r)) for (const x of r) out.push(x);
        else out.push(r);
      });
      return out;
    },
  });
}

// MARK: Canvas

type Ctx = CanvasRenderingContext2D;
const ctx2d = typeof CanvasRenderingContext2D === 'undefined' ? null : CanvasRenderingContext2D.prototype;

/** `rgb(1 2 3 / 0.5)` as the `rgba(1,2,3,0.5)` every canvas takes. */
function oldColour(v: unknown): unknown {
  if (typeof v !== 'string') return v;
  const m = /^rgba?\(\s*([\d.]+)\s+([\d.]+)\s+([\d.]+)\s*(?:\/\s*([\d.]+)(%?)\s*)?\)$/.exec(v);
  if (!m) return v;
  const a = m[4] === undefined ? 1 : m[5] ? Number(m[4]) / 100 : Number(m[4]);
  return `rgba(${m[1]},${m[2]},${m[3]},${a})`;
}

if (ctx2d) {
  const probe = document.createElement('canvas').getContext('2d');
  let modern = false;
  if (probe) {
    probe.fillStyle = '#000000';
    probe.fillStyle = 'rgb(1 2 3 / 0.5)';
    modern = probe.fillStyle !== '#000000';
  }
  if (!modern) {
    for (const name of ['fillStyle', 'strokeStyle', 'shadowColor']) {
      const d = Object.getOwnPropertyDescriptor(ctx2d, name);
      if (!d || !d.set || !d.get) continue;
      const set = d.set;
      Object.defineProperty(ctx2d, name, {
        configurable: true,
        enumerable: d.enumerable,
        get: d.get,
        set(this: Ctx, v: unknown) {
          set.call(this, oldColour(v));
        },
      });
    }
    const add = CanvasGradient.prototype.addColorStop;
    CanvasGradient.prototype.addColorStop = function (offset: number, colour: string) {
      add.call(this, offset, oldColour(colour) as string);
    };
  }

  /** One radius all round, which is all the app asks for. */
  const roundRect = function (this: Ctx | Path2D, x: number, y: number, w: number, h: number, radius: number | number[] = 0) {
    const r = Math.max(0, Math.min(Array.isArray(radius) ? radius[0] ?? 0 : radius, Math.abs(w) / 2, Math.abs(h) / 2));
    this.moveTo(x + r, y);
    this.arcTo(x + w, y, x + w, y + h, r);
    this.arcTo(x + w, y + h, x, y + h, r);
    this.arcTo(x, y + h, x, y, r);
    this.arcTo(x, y, x + w, y, r);
    this.closePath();
  };
  if (typeof ctx2d.roundRect !== 'function') (ctx2d as unknown as { roundRect: unknown }).roundRect = roundRect;
  if (typeof Path2D !== 'undefined' && typeof Path2D.prototype.roundRect !== 'function') (Path2D.prototype as unknown as { roundRect: unknown }).roundRect = roundRect;

  // Only the little colour wheel is drawn with one: its colours side by side say as much.
  if (typeof ctx2d.createConicGradient !== 'function') {
    (ctx2d as unknown as { createConicGradient: unknown }).createConicGradient = function (this: Ctx) {
      return this.createLinearGradient(0, 0, this.canvas.width, 0);
    };
  }
}

export {};
