// What the 小红书 container keeps of the window (§3.11), told apart by the shape of its buttons:
// - a phone of one piece, and the Duo's inner screen held upright: the status bar runs along the
//   top and the capsule lies under it, wide. It takes its own corner of that row (`blocks`), and
//   the row beside it stays in use.
// - the Duo's outer screen, and its inner one held sideways: status and buttons stand in a column
//   down the right. The page gives up that column, and nothing of its height.
import type { Insets } from './types';

export interface Rect {
  left: number;
  top: number;
  right: number;
  bottom: number;
  width: number;
  height: number;
}
export interface WindowInfo {
  windowWidth?: number;
  windowHeight?: number;
  safeArea?: Partial<Rect>;
  gestureArea?: Partial<Rect>;
  menuButtons?: Record<string, Rect | null | undefined>;
}

const shown = (r: Partial<Rect> | null | undefined): r is Rect => !!r && r.width! > 0 && r.height! > 0 && [r.left, r.top, r.right, r.bottom].every((v) => Number.isFinite(v));

/** The box round all of them. */
function around(rects: Rect[]): Rect {
  const left = Math.min(...rects.map((r) => r.left)), top = Math.min(...rects.map((r) => r.top));
  const right = Math.max(...rects.map((r) => r.right)), bottom = Math.max(...rects.map((r) => r.bottom));
  return { left, top, right, bottom, width: right - left, height: bottom - top };
}

/** `client` is the version as 9550 for 9.55.0. Null when the container has nothing (sound) to say. */
export function windowInsets(info: WindowInfo | null | undefined, client: number | null): Insets | null {
  if (!info || client === null || client < 9490) return null;
  const W = info.windowWidth ?? 0, H = info.windowHeight ?? 0, safe = info.safeArea;
  if (!(W > 0 && H > 0) || !safe || ![safe.left, safe.top, safe.right, safe.bottom].every((v) => Number.isFinite(v))) return null;
  // Older containers close the page on a swipe in from the left edge.
  const swipe = shown(info.gestureArea) ? info.gestureArea.right : 0;
  const next: Insets = {
    top: Math.max(0, safe.top!),
    left: Math.max(0, safe.left!, swipe),
    right: Math.max(0, W - safe.right!),
    bottom: Math.max(0, H - safe.bottom!),
    blocks: [],
  };
  const { capsule, back, me, share } = info.menuButtons ?? {};
  const single = [back, me, share].filter(shown);
  // The older separate buttons are taken together on each side: one over the other, they make a column.
  const sides = [single.filter((r) => r.left + r.width / 2 < W / 2), single.filter((r) => r.left + r.width / 2 >= W / 2)];
  const groups = client >= 9550 && shown(capsule) ? [capsule] : sides.filter((g) => g.length).map(around);
  for (const r of groups) {
    const fromLeft = r.right, fromRight = W - r.left;
    // Standing, and nearer to its side than to the top: the side is what it costs least to give up.
    if (r.height > r.width && Math.min(fromLeft, fromRight) < r.bottom) {
      if (fromLeft < fromRight) next.left = Math.max(next.left, fromLeft);
      else next.right = Math.max(next.right, fromRight);
    } else next.blocks.push({ x: r.left, y: r.top, w: r.width, h: r.height });
  }
  if (next.left + next.right >= W || next.top + next.bottom >= H) return null;
  return next;
}
