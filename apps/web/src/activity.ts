// Whether the visitor's hand is on the app right now: a finger down, a scroll gliding, a sheet in
// flight, or a screen other than the gallery up (the desk, the playback). Background work (writing
// the samples' ink, see rebuild.ts; warming the desk's shaders) waits for a pause on the gallery,
// so that it never takes frames from what is being touched: on a phone it shares one GPU and one
// thread with the page.

let last = -Infinity;
/** A screen is up that background work must keep out of entirely (the desk, the playback). */
let away = false;

export function noteActivity() {
  last = performance.now();
}

/** Holds all background work while the desk (or the playback) is up; it picks up again once the
 *  gallery is back and has been left alone for a moment. */
export function setAway(on: boolean) {
  if (on === away) return;
  away = on;
  // Coming back counts as activity, so the work does not jump on the first frame of the gallery.
  noteActivity();
}

const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

type IdleDeadline = { timeRemaining(): number };
const ric = (globalThis as { requestIdleCallback?: (cb: (d: IdleDeadline) => void, o?: { timeout: number }) => number }).requestIdleCallback;

/** Waits for the browser to have nothing else to do, and says for how many ms (Safari has no
 *  `requestIdleCallback`: a short slice after a timeout there). */
function idle(): Promise<number> {
  if (!ric) return sleep(16).then(() => 10);
  return new Promise((resolve) => ric((d) => resolve(d.timeRemaining()), { timeout: 400 }));
}

const quietEnough = (quiet: number) => !away && performance.now() - last >= quiet;

/**
 * Resolves once nothing has been touched for `quiet` ms, the gallery is the screen up, and the
 * browser is idle; with how many ms of idle time there are to use (often under a frame).
 */
export async function whenIdle(quiet = 300): Promise<number> {
  for (;;) {
    while (!quietEnough(quiet)) await sleep(away ? 250 : 80);
    const budget = await idle();
    if (quietEnough(quiet)) return budget;
  }
}
