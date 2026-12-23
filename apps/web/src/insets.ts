// Keeping the controls clear of what the host puts over the window: the edges it reserves, and
// its own buttons (the 小红书 container's capsule). In a browser there is nothing to keep clear of.
import { host } from './host';

/**
 * How much of a row from `left` to `right`, `h` tall at `y`, is free: a button of the host's on
 * that row takes its end of it, and leaves the rest.
 */
export function freeSpan(y: number, h: number, left: number, right: number, gap = 10): [number, number] {
  let l = left, r = right;
  for (const b of host.insets().blocks) {
    if (b.y >= y + h || b.y + b.h <= y || b.x >= r || b.x + b.w <= l) continue;
    if (b.x + b.w / 2 > (left + right) / 2) r = Math.min(r, b.x - gap);
    else l = Math.max(l, b.x + b.w + gap);
  }
  return [l, Math.max(l, r)];
}

/** Where the controls along the top start: `rest` from the edge, or just under what the host reserves. */
export const topEdge = (rest: number) => Math.max(rest, host.insets().top + 8);

/**
 * The part of the window a panel over the page may lie in: inside the edges the host reserves, and
 * under its buttons along the top. All of the window in a browser.
 */
export function clearArea(W: number, H: number): { x: number; y: number; w: number; h: number } {
  const ins = host.insets();
  const top = ins.blocks.reduce((t, b) => (b.y + b.h / 2 < H / 2 ? Math.max(t, b.y + b.h) : t), ins.top);
  return { x: ins.left, y: top, w: W - ins.left - ins.right, h: H - top - ins.bottom };
}
