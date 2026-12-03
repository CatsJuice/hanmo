// Whether the visitor's hand is on the app right now: a finger down, a scroll gliding, a sheet in
// flight. Background work (writing the samples' ink, see rebuild.ts) waits for a pause, so that it
// never takes frames from what is being touched: on a phone it shares one GPU and one thread
// with the page.

let last = -Infinity;

export function noteActivity() {
  last = performance.now();
}

/** Resolves once nothing has been touched for `quiet` ms (at once when that is so already). */
export async function whenIdle(quiet = 300) {
  while (performance.now() - last < quiet) await new Promise((resolve) => setTimeout(resolve, 80));
}
