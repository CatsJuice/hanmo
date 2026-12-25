// Pictures of a blank sheet, painted with the paper's own shaders, so the sheet editor shows the
// paper as it will be laid (SheetPictures on iOS). They are painted into textures of the canvas
// that shows them, at once: nothing is read back from the GPU or handed from one context to
// another, so a sheet whose size is being dragged is painted anew every frame without a hitch.
import { findPaper, type SheetSpec } from '@hanmo/core';
import { SheetPainter, type GL, type SheetPicture } from '@hanmo/render';
import type { Compositor } from '../gfx/compositor';

/** A painted sheet as the compositor draws it: its first row is the sheet's bottom. */
export interface Painted {
  sig: string;
  picture: SheetPicture;
  /** Changes whenever the picture does. */
  id: number;
}

const painters = new WeakMap<GL, SheetPainter>();

function painter(gl: GL) {
  let p = painters.get(gl);
  if (!p) painters.set(gl, (p = new SheetPainter(gl)));
  return p;
}

export const sheetSig = (s: SheetSpec) =>
  `${s.paperID}|${s.widthCM}|${s.heightCM}|${s.guide.style}|${s.guide.rows}|${s.guide.cols}|${s.guide.margin}|${s.guide.fit ?? 'stretch'}|${s.guide.autoRows ? 1 : 0}|${s.guide.gap ?? 0}`;

/**
 * The sheet with its guides, `longSide` pixels along its longer side. `had` is the picture this
 * one takes the place of: handed back as it is when it already shows this sheet, painted over or
 * let go otherwise. Null for a sheet of no size.
 */
export function paintSheet(gfx: Compositor, spec: SheetSpec, longSide: number, had: Painted | null): Painted | null {
  if (!(spec.widthCM > 0) || !(spec.heightCM > 0) || gfx.gl.isContextLost()) return had;
  const sig = `${sheetSig(spec)}|${longSide}`;
  if (had?.sig === sig) return had;
  const picture = painter(gfx.gl).paint(findPaper(spec.paperID), spec.guide, spec.widthCM, spec.heightCM, longSide, had?.picture);
  return { sig, picture, id: gfx.retexture(picture.tex) };
}

export function releaseSheet(gfx: Compositor, p: Painted | null) {
  if (p && !gfx.gl.isContextLost()) painter(gfx.gl).release(p.picture);
}

/** The small pictures of 常用纸样, kept by what they show. */
const thumbs = new WeakMap<GL, Map<string, Painted>>();
const MAX_THUMBS = 128;

export function sheetThumbnail(gfx: Compositor, spec: SheetSpec, longSide: number): Painted | null {
  let kept = thumbs.get(gfx.gl);
  if (!kept) thumbs.set(gfx.gl, (kept = new Map()));
  const sig = `${sheetSig(spec)}|${longSide}`;
  const had = kept.get(sig);
  if (had) {
    // The one asked for last is the last to go.
    kept.delete(sig);
    kept.set(sig, had);
    return had;
  }
  const made = paintSheet(gfx, spec, longSide, null);
  if (!made) return null;
  kept.set(sig, made);
  if (kept.size > MAX_THUMBS) {
    const [oldest, p] = kept.entries().next().value as [string, Painted];
    kept.delete(oldest);
    releaseSheet(gfx, p);
  }
  return made;
}
