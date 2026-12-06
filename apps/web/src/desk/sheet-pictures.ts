// Pictures of a blank sheet, drawn with the paper renderer itself, so the sheet editor shows the
// paper as it will be laid (SheetPictures on iOS). One renderer for the large preview and one for
// the small pictures of 常用纸样, so the two do not keep resizing each other's textures.
import { findPaper, type SheetSpec } from '@hanmo/core';
import { createContext, PaperRenderer } from '@hanmo/render';

class SheetPictures {
  private renderer: PaperRenderer | null = null;
  private made: { w: number; h: number; detail: number } | null = null;
  private cache = new Map<string, ImageBitmap>();
  private asked = new Map<string, Promise<ImageBitmap | null>>();

  constructor(private readonly cached: boolean) {}

  /** The sheet with its guides, `longSide` pixels along its longer side. */
  picture(spec: SheetSpec, longSide: number): Promise<ImageBitmap | null> {
    const sig = `${sheetSig(spec)}|${longSide}`;
    const kept = this.cache.get(sig);
    if (kept) return Promise.resolve(kept);
    const asked = this.asked.get(sig);
    if (asked) return asked;
    const made = this.draw(spec, longSide);
    if (!this.cached) return made;
    this.asked.set(sig, made);
    return made.then((b) => {
      this.asked.delete(sig);
      if (b) this.cache.set(sig, b);
      return b;
    });
  }

  /** A picture already made, without waiting. */
  ready(spec: SheetSpec, longSide: number) {
    return this.cache.get(`${sheetSig(spec)}|${longSide}`) ?? null;
  }

  private async draw(spec: SheetSpec, longSide: number): Promise<ImageBitmap | null> {
    if (!(spec.widthCM > 0) || !(spec.heightCM > 0)) return null;
    if (!this.renderer) {
      const canvas = document.createElement('canvas');
      canvas.width = canvas.height = 1;
      this.renderer = new PaperRenderer(createContext(canvas));
      this.renderer.fineBudget = 4_000_000;
    }
    const r = this.renderer;
    // The paper is simulated small and its detail drawn at the size asked for.
    const simSide = Math.min(560, Math.max(64, longSide));
    const k = simSide / Math.max(spec.widthCM, spec.heightCM);
    const w = Math.max(8, Math.round(spec.widthCM * k)), h = Math.max(8, Math.round(spec.heightCM * k));
    const detail = Math.max(1, longSide / simSide);
    const paperChanged = r.paper.id !== spec.paperID;
    r.paper = findPaper(spec.paperID);
    if (this.made?.w !== w || this.made?.h !== h || this.made?.detail !== detail) {
      // Lays fresh paper too.
      r.resize(w, h, detail);
      this.made = { w, h, detail };
    } else if (paperChanged) {
      r.regeneratePaper();
    }
    r.pxPerCM = k;
    r.guide = { ...spec.guide };
    const img = r.image(longSide, true);
    return img ? createImageBitmap(img) : null;
  }
}

export const sheetSig = (s: SheetSpec) =>
  `${s.paperID}|${s.widthCM}|${s.heightCM}|${s.guide.style}|${s.guide.rows}|${s.guide.cols}|${s.guide.margin}|${s.guide.fit ?? 'stretch'}|${s.guide.autoRows ? 1 : 0}|${s.guide.gap ?? 0}`;

export const previewPictures = new SheetPictures(false);
export const thumbnailPictures = new SheetPictures(true);
