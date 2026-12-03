// `?embed`: the app running inside the iPad on the home page (apps/site/public/index.html).
// The page lays the frame out at a fixed iPad size and scales it down, so the canvas renders at
// the density it is shown at rather than the window's. Until the visitor taps into it, the app
// leaves the wheel and vertical swipes to the page, so it does not trap scrolling.

export const EMBED = new URLSearchParams(location.search).has('embed') && window.parent !== window;

let scale = 1;
let engaged = false;
let onFirstEngage: () => void;
/** Resolves the first time the visitor taps into the app (at once when not embedded). */
export const firstEngaged = new Promise<void>((resolve) => (onFirstEngage = resolve));
if (!EMBED) onFirstEngage!();

function measure() {
  const frame = window.frameElement;
  if (!frame || !innerWidth) return;
  scale = frame.getBoundingClientRect().width / innerWidth || 1;
}

/** Device pixels per CSS pixel for the canvas. */
export function pixelRatio(): number {
  const dpr = devicePixelRatio || 1;
  if (!EMBED) return Math.min(2, dpr);
  // In steps of a quarter, so small changes in the page's width do not re-rasterise everything.
  return Math.min(2, Math.max(0.75, Math.ceil(dpr * scale * 4) / 4));
}

/** The app may take the wheel (and touch scrolling) for itself. */
export const engagedWithApp = () => !EMBED || engaged;

function engage(on: boolean) {
  engaged = on;
  if (on) onFirstEngage();
  document.documentElement.classList.toggle('engaged', on);
}

/** Sets up the embedded mode; the app calls `tellReady` once its first screen is fully drawn. */
export function setupEmbed(canvas: HTMLCanvasElement) {
  if (!EMBED) return;
  document.documentElement.classList.add('embed');
  measure();
  // The page dispatches `resize` here when it rescales the frame.
  addEventListener('resize', measure);
  canvas.addEventListener('pointerdown', () => engage(true), true);
  addEventListener('blur', () => engage(false));
  try {
    parent.document.addEventListener('pointerdown', () => engage(false), true);
  } catch {
    // Not the same origin: blur still lets go.
  }
}

let told = false;
export function tellReady() {
  if (!EMBED || told) return;
  told = true;
  // After the frame that drew it is on screen.
  requestAnimationFrame(() => parent.postMessage({ type: 'hanmo:ready' }, location.origin));
}

let shown = '';
/** Tells the page which screen is up, so it can hide the iPad's status bar over the desk. */
export function tellScreen(name: 'gallery' | 'desk' | 'playback') {
  if (!EMBED || name === shown) return;
  shown = name;
  parent.postMessage({ type: 'hanmo:screen', name }, location.origin);
}
