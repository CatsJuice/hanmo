// `?fps`: a small readout of how the app is keeping up, for looking at on a real device (Safari on
// a phone has no frame meter of its own): frames per second while it is drawing, the longest
// gap between two frames, and the script time a frame takes. What the GPU spends shows up only as
// the first two.

export function frameMeter(): ((now: number, scriptMS: number) => void) | null {
  if (!new URLSearchParams(location.search).has('fps')) return null;
  const box = document.createElement('div');
  Object.assign(box.style, {
    position: 'fixed',
    left: 'max(8px, env(safe-area-inset-left))',
    bottom: 'max(8px, env(safe-area-inset-bottom))',
    padding: '3px 7px',
    borderRadius: '6px',
    background: 'rgb(0 0 0 / 0.7)',
    color: '#fff',
    font: '11px ui-monospace, Menlo, monospace',
    pointerEvents: 'none',
    zIndex: '10',
  });
  document.body.appendChild(box);
  let prev = 0, since = 0, frames = 0, span = 0, worst = 0, script = 0;
  return (now, scriptMS) => {
    const gap = now - prev;
    prev = now;
    // A long gap is the app sitting still with nothing to draw, not a slow frame.
    if (gap < 250) {
      frames++;
      span += gap;
      worst = Math.max(worst, gap);
    }
    script += scriptMS;
    if (now - since < 500 || !frames) return;
    box.textContent = `${Math.round((1000 * frames) / span)} fps · worst ${worst.toFixed(0)} ms · js ${(script / frames).toFixed(1)} ms`;
    since = now;
    frames = span = worst = script = 0;
  };
}
