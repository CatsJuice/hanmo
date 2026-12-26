// Port of apps/ios/Hanmo/Desk/DeskView.swift onto the canvas: the sheet on the desk, the tools on
// a clear glass dock to the right (along the bottom in portrait), glass controls along the top.
import { BRUSHES, fitCopybook, findPaper, fullGuide, inkEvaporation, isReplayable, type Artwork, type Copybook, type InkRecording, type SheetSpec } from '@hanmo/core';
import { Inkstone, type IRect } from '@hanmo/render';
import type { Compositor, Rect } from '../gfx/compositor';
import type { PEvent, UI } from '../gfx/ui';
import { alpha, BLUE, button, deskText, dialog, glassButton, popover, resetTip, SANS, SERIF, textField } from '../gfx/widgets';
import { currentDesk, type Desk } from '../prefs';
import { DeskSession } from '../session';
import { store } from '../store';
import { BRUSH_LEAN, BrushCursor } from './brushCursor';
import { brushMetrics } from './brushHead';
import { rubberMetrics } from './rubber';
import { host } from '../host';
import { freeSpan, topEdge } from '../insets';
import { PaperScene, type SheetExport } from './paper';
import { playPaperSwap, reducedMotion } from './paperSwap';
import { brushPanel, brushSprite, copybookPanel, deskPanel, eraserPanel, inkPanel, penPanel, pickImage, rubberSprite, sharePanel, type Content } from './panels';
import { sheetEditor } from './sheet-editor';

type Panel = 'brush' | 'ink' | 'paper' | 'desk' | 'pen' | 'share' | 'eraser' | 'copybook';

/** A copybook's picture is kept no larger than this on its long side. */
const COPYBOOK_MAX_SIDE = 2400;

interface HeaderLayout {
  x: number;
  y: number;
  /** Where the row ends, short of a button of the host's. */
  right: number;
  rows: number;
  perRow: number;
  pitch: number;
  bottom: number;
}

export interface DeskLayout {
  landscape: boolean;
  area: Rect;
  /** Where in `area` the sheet lies at rest; zoomed in, it takes all of it. */
  rest: Rect;
  header: HeaderLayout;
  dock: Rect;
  bowl: number;
  scale: number;
}

/** How tall each thing on the brush rest lies (the brushes, then the rubber), the gap between them and the height of them all. */
function brushRest(scale: number) {
  const metrics = BRUSHES.map((k) => brushMetrics(k, scale));
  const itemH = metrics.map((m) => Math.max(30, m.diameter + 10));
  itemH.push(Math.max(30, rubberMetrics(scale).thickness + 10));
  const gap = 6 * scale;
  return { metrics, itemH, gap, height: itemH.reduce((a, b) => a + b, 0) + gap * (itemH.length - 1) };
}

/** The buttons along the top: beside a button of the host's that is on the row, not under it. */
function headerLayout(area: Rect, count: number): HeaderLayout {
  const y = topEdge(12);
  const edgeL = area.x + 12, edgeR = area.x + area.w - 12;
  let [x, right] = freeSpan(y, 44, edgeL, edgeR);
  // Where the row does not fit (a phone held upright), the buttons go in two rows and the
  // title is left to the library.
  const rows = right - x >= count * 52 - 8 ? 1 : 2;
  if (rows > 1) [x, right] = freeSpan(y, 96, edgeL, edgeR);
  const perRow = Math.ceil(count / rows);
  const pitch = rows === 1 ? 52 : Math.min(52, (right - x + 8) / perRow);
  return { x, y, right, rows, perRow, pitch, bottom: y + rows * 52 - 8 };
}

export function deskLayout(w: number, h: number, buttons: number): DeskLayout {
  // Inside what the host keeps of the window's edges.
  const ins = host.insets();
  const landscape = w >= h;
  // What is left of the width, which is what the dock along the bottom has to fit in.
  const room = w - ins.left - ins.right;
  const bowl = landscape ? Math.min(176, h * 0.165) : Math.min(170, room * 0.17);
  // Brushes at the size the window has room for: larger on a large one, smaller on a phone.
  const scale = landscape ? (h > 950 || w > 1300 ? 1.3 : 1.1) : h > 950 && room >= 700 ? 1.3 : Math.min(1.1, Math.max(0.85, room / 430));
  if (landscape) {
    const dw = bowl + 52;
    const x = w - ins.right - 12 - dw;
    // Down the side, and so under a button of the host's that is in that corner.
    let y = topEdge(12);
    for (const b of ins.blocks) if (b.x + b.w > x && b.x < x + dw && b.y < h / 2) y = Math.max(y, b.y + b.h + 8);
    const area = { x: ins.left, y: ins.top, w: x - ins.left, h: h - ins.top - ins.bottom };
    return { landscape, bowl, scale, dock: { x, y, w: dw, h: h - ins.bottom - 12 - y }, area, rest: area, header: headerLayout(area, buttons) };
  }
  // Along the bottom the dock is as tall as its tallest piece: the brush rest can stand taller
  // than a small bowl.
  const dh = Math.max(bowl + 64, brushRest(scale).height + 28);
  const y = h - ins.bottom - 12 - dh;
  const area = { x: ins.left, y: ins.top, w: w - ins.left - ins.right, h: y - ins.top };
  const header = headerLayout(area, buttons);
  // With the host's buttons along the top (a phone of one piece), the sheet at rest starts under
  // them and the desk's own, as it does under the bar on iOS. With them down the side (the Duo),
  // the top is the desk's alone and the sheet has all of it.
  const top = ins.blocks.reduce((t, b) => Math.max(t, b.y + b.h), header.bottom) - 4;
  const rest = ins.blocks.length ? { ...area, y: top, h: area.y + area.h - top } : area;
  return { landscape, bowl, scale, dock: { x: 12 + ins.left, y, w: w - 24 - ins.left - ins.right, h: dh }, area, rest, header };
}

const now = () => performance.now() / 1000;
/** How many round buttons the header row holds before the title. */
const HEADER_BUTTONS = 9;

/** A bowl drawn into the shared canvas. */
class BowlDrawable {
  rect: Rect = { x: 0, y: 0, w: 0, h: 0 };
  /** The bowl has been worked out at least once, so it has something to show. */
  stepped = false;
  constructor(readonly stone: Inkstone) {}
  draw(_s: IRect, viewW: number, viewH: number, dpr: number) {
    this.stone.draw(this.rect.x * dpr, this.rect.y * dpr, this.rect.w * dpr, viewW, viewH);
  }
}

export class DeskScreen {
  readonly session = new DeskSession();
  artwork: Artwork;
  readonly paper: PaperScene;
  private ink: BowlDrawable;
  private water: BowlDrawable;
  private panel: Panel | null = null;
  private anchor: Rect = { x: 0, y: 0, w: 0, h: 0 };
  /** The glass button each panel last opened from, which turns into it and back. */
  private panelFrom = new Map<Panel, { key: string; icon: string; rect: Rect }>();
  /** How far each panel still is from gone, last frame: its button stays hidden until it is back. */
  private panelShown = new Map<Panel, number>();
  private confirmingClear = false;
  /** Asking before a sample goes back to how it came; then how far its ink is written again. */
  private confirmingReset = false;
  private resetting: number | null = null;
  /** A new sheet of another size, asked about before it is laid. */
  private resizing: SheetSpec | null = null;
  /** 换纸: the sheet as it is being changed, before it is applied. */
  private editingSheet: SheetSpec | null = null;
  private inkDirty = false;
  private metaDirty = false;
  private thumbDirty = false;
  private editGen = 0;
  private saving: Promise<boolean> | null = null;
  private closing = false;
  private saveFailed: 'close' | 'replay' | null = null;
  private saveTimer = 0;
  loaded = false;
  /** False while the sheet is still flying in from the gallery: the desk lies bare until it lands. */
  showSheet = true;
  /** True while cutting out the sheet alone for the closing flight. */
  hideChrome = false;
  error: string | null = null;
  private disposed = false;
  private lastSession = this.session.get();
  private shownBrushLoad = this.session.get().load;
  private lastUI: UI | null = null;
  /** When the pen last wrote with a dry brush, for the "dip the brush" notice. */
  private dryAt = -Infinity;
  /** The old sheet is being thrown away and the new one unrolled. */
  private swapping = false;
  /** The layout last drawn. */
  private layout: DeskLayout | null = null;
  /** The brush drawn under a mouse on the sheet. */
  private cursor: BrushCursor;
  /** A picture picked for the copybook is being read; the last one could not be. */
  private readingCopybook = false;
  private copybookFailed = false;

  constructor(
    private gfx: Compositor,
    artwork: Artwork,
    private hooks: { invalidate: () => void; close: (work: Artwork) => void; replay: (work: Artwork, recording: InkRecording) => void },
    private ephemeral = false,
  ) {
    this.artwork = artwork;
    this.cursor = new BrushCursor(gfx.dpr);
    const gl = gfx.gl;
    this.paper = new PaperScene(gl, this.session.brushState, {
      onHistory: () => hooks.invalidate(),
      onStrokeEnd: () => this.markInkDirty(),
      onWake: () => hooks.invalidate(),
      onDry: () => {
        this.dryAt = now();
        hooks.invalidate();
      },
      onCopybook: (c) => {
        this.artwork = { ...this.artwork, copybook: c };
        this.markMetaDirty(true);
      },
    });
    this.paper.dpr = gfx.dpr;
    this.paper.setPaper(findPaper(artwork.paperID));
    this.paper.setGuide(artwork.guide);
    this.paper.setDecor(artwork.decor);
    this.paper.setEvaporation(inkEvaporation(this.session.get().ink));
    // 特效：雪. Only a work that came with it has it: there is nowhere here to turn it on.
    if (artwork.snow) this.paper.setSnow(artwork.snow.size, artwork.snow.fill ?? 0);
    const stone = (water: boolean) => {
      const s = new Inkstone(gl, this.session.brushState, water);
      s.onWake = () => hooks.invalidate();
      return new BowlDrawable(s);
    };
    this.ink = stone(false);
    this.water = stone(true);
    this.session.subscribe(() => {
      const s = this.session.get();
      const prev = this.lastSession;
      this.lastSession = s;
      if (s.ink !== prev.ink) this.paper.setEvaporation(inkEvaporation(s.ink));
      if (s.ink !== prev.ink || s.brush !== prev.brush || s.waterEpoch !== prev.waterEpoch) {
        this.ink.stone.wake();
        this.water.stone.wake();
      }
      hooks.invalidate();
    });
    document.addEventListener('visibilitychange', this.onVisibilityChange);
    addEventListener('pagehide', this.onPageHide);
    addEventListener('beforeunload', this.onBeforeUnload);
    addEventListener('hanmo:open-share', this.onOpenShare);
  }

  /** Reads the ink and lays the sheet out. */
  async load() {
    const work = this.artwork;
    const [ink, fine, recording, picture] = this.ephemeral
      ? [null, null, null, null]
      : await Promise.all([store.loadInk(work), store.loadFine(work), store.loadRecording(work), work.copybook ? store.loadCopybook(work) : null]);
    if (this.disposed) return;
    this.paper.layOut(work.widthCM, work.heightCM, ink, fine, recording);
    this.paper.setCopybook(work.copybook ?? null);
    if (picture) void this.showCopybook(picture).catch((e) => console.warn('Copybook not shown', e));
    this.loaded = true;
    if (this.ephemeral) this.paper.runDemo();
    this.hooks.invalidate();
  }

  dispose() {
    this.disposed = true;
    clearTimeout(this.saveTimer);
    document.removeEventListener('visibilitychange', this.onVisibilityChange);
    removeEventListener('pagehide', this.onPageHide);
    removeEventListener('beforeunload', this.onBeforeUnload);
    removeEventListener('hanmo:open-share', this.onOpenShare);
    this.lastUI?.forget('sharepanel');
    this.session.dispose();
    this.cursor.dispose();
    this.paper.dispose();
    this.ink.stone.dispose();
    this.water.stone.dispose();
  }

  // MARK: Copybook

  /** Puts a copybook's picture on the sheet. */
  private async showCopybook(picture: Blob) {
    const bitmap = await createImageBitmap(picture, { premultiplyAlpha: 'premultiply' });
    if (!this.disposed) this.paper.setCopybookImage(bitmap);
    bitmap.close();
    this.hooks.invalidate();
  }

  /** Takes a picture from the visitor's files as the work's copybook, and lets them place it. */
  private pickCopybook() {
    pickImage((file) => {
      this.readingCopybook = true;
      this.copybookFailed = false;
      this.hooks.invalidate();
      void (async () => {
        try {
          const source = await createImageBitmap(file);
          const k = Math.min(1, COPYBOOK_MAX_SIDE / Math.max(source.width, source.height));
          const w = Math.max(1, Math.round(source.width * k)), h = Math.max(1, Math.round(source.height * k));
          const canvas = document.createElement('canvas');
          canvas.width = w;
          canvas.height = h;
          const ctx = canvas.getContext('2d')!;
          ctx.imageSmoothingQuality = 'high';
          ctx.drawImage(source, 0, 0, w, h);
          source.close();
          // A photograph stays a JPEG; anything else may be see-through.
          const picture = await new Promise<Blob | null>((resolve) => canvas.toBlob(resolve, file.type === 'image/jpeg' ? 'image/jpeg' : 'image/png', 0.9));
          if (!picture) throw new Error('The picture could not be encoded');
          if (this.disposed) return;
          const next = { ...this.artwork, copybook: fitCopybook(w, h, this.artwork.widthCM, this.artwork.heightCM), updatedAt: Date.now() };
          if (!this.ephemeral) {
            await store.saveCopybook(next, picture);
            store.update(next);
          }
          await this.showCopybook(picture);
          if (this.disposed) return;
          this.artwork = next;
          this.paper.setCopybook(next.copybook ?? null);
          this.markMetaDirty(true);
          this.panel = null;
          this.paper.setPlacingCopybook(true);
        } catch (e) {
          console.warn('Copybook not read', e);
          this.copybookFailed = true;
        }
        this.readingCopybook = false;
        this.hooks.invalidate();
      })();
    });
  }

  private setCopybook(c: Copybook | null) {
    this.update({ ...this.artwork, copybook: c });
  }

  private removeCopybook() {
    this.paper.setPlacingCopybook(false);
    this.paper.setCopybookImage(null);
    const next = { ...this.artwork, copybook: null, updatedAt: Date.now() };
    this.artwork = next;
    this.paper.setCopybook(null);
    if (!this.ephemeral) {
      void store.saveCopybook(next, null);
      store.update(next);
    }
    this.markMetaDirty(true);
  }

  // MARK: The brush under a mouse

  /** The brush under the mouse is over the sheet rather than a bowl. */
  private cursorOnSheet = true;

  /**
   * The brush in the hand and its ink, drawn to the scale of the sheet so what it presses out
   * matches the ink; over the bowls, to the sheet's scale before any zoom.
   */
  private lookCursor() {
    const bs = this.session.brushState;
    const scale = this.paper.screenPxPerCM / (this.cursorOnSheet ? 1 : this.paper.zoom);
    this.cursor.setDpr(this.gfx.dpr);
    this.cursor.setLook({ kind: bs.kind, ink: bs.inkRGB, load: bs.load, maxWidth: bs.maxWidthCM * scale });
  }

  /** The brush, not the rubber, is in the hand, and the sheet is taking the pen. */
  private get brushInHand() {
    return !this.session.get().erasing && !this.paper.replaying && !this.paper.placingCopybook;
  }

  /** A mouse writes with the brush drawn under it; a pen is its own tip and wants no cursor. With the rubber, cross hairs. */
  private brushCursor = (e: PointerEvent) => (e.pointerType === 'pen' || this.brushInHand ? 'none' : 'crosshair');

  /** Over the sheet: the brush's cursor, or what a press would do to the copybook being placed. */
  private sheetCursor = (e: PointerEvent) => {
    if (!this.paper.placingCopybook) return this.brushCursor(e);
    const grip = this.paper.copybookGrip({ x: e.clientX, y: e.clientY });
    return grip === 'turn' ? 'grab' : grip === 'size' ? 'nwse-resize' : 'move';
  };

  /**
   * Draws the brush under a mouse, or takes it away. `press` is how hard it is pushed down when
   * no stroke on the sheet says so (in the bowls).
   */
  private follow(p: PEvent | null, pressed: boolean, bowl?: BowlDrawable) {
    if (p && this.brushInHand && p.e.pointerType === 'mouse') {
      const onSheet = !bowl;
      // The brush is pushed into a bowl about as hard as the stone reckons a mouse presses.
      const press = bowl ? 0.55 : 0;
      if (onSheet !== this.cursorOnSheet) {
        this.cursorOnSheet = onSheet;
        this.lookCursor();
      }
      this.cursor.setPose(this.paper.brushPose);
      this.cursor.show(p.x, p.y, pressed, press);
      // In a bowl the brush is pushed into the ink, goes under and drinks.
      if (bowl) {
        // How far the liquid runs on from the tip the way the brush leans up out of it.
        const r = bowl.rect, R = (r.w / 2) * Inkstone.POOL_RADIUS;
        const cx = p.x - (r.x + r.w / 2), cy = p.y - (r.y + r.h / 2);
        const b = cx * BRUSH_LEAN[0] + cy * BRUSH_LEAN[1];
        const room = -b + Math.sqrt(Math.max(0, b * b - (cx * cx + cy * cy - R * R)));
        // Going in from the edge of the liquid, the brush goes deeper the further in it is.
        const under = (R - Math.hypot(cx, cy)) / (0.35 * R);
        this.cursor.soak(pressed ? { x: p.x, y: p.y } : null, press, { water: bowl.stone.water, under, room });
      }
    } else this.cursor.hide();
  }

  private onVisibilityChange = () => {
    if (document.visibilityState === 'hidden') void this.save();
  };

  private onPageHide = () => {
    void this.save();
  };

  private onBeforeUnload = (e: BeforeUnloadEvent) => {
    if (!this.ephemeral && (this.inkDirty || this.metaDirty || this.saving || this.paper.writing)) {
      e.preventDefault();
    }
  };

  private onOpenShare = () => {
    if (this.disposed || this.closing) return;
    const shareFrom = this.panelFrom.get('share');
    if (shareFrom) this.anchor = shareFrom.rect;
    this.lastUI?.forget('sharepanel');
    this.panel = 'share';
    this.hooks.invalidate();
  };

  // MARK: Saving

  private async persistWorkMeta(work: Artwork): Promise<void> {
    const res: unknown = store.update(work);
    if (res && typeof (res as Promise<unknown>).then === 'function') {
      await (res as Promise<unknown>);
    } else {
      await host.db.put('works', structuredClone(work));
    }
  }

  save(): Promise<boolean> {
    const run = () => this.performSave();
    const next = (this.saving ?? Promise.resolve(true)).then(run, run);
    const clear = () => {
      if (this.saving === tracked) this.saving = null;
    };
    const tracked = next.then(
      (ok) => {
        clear();
        return ok;
      },
      (err) => {
        clear();
        throw err;
      },
    );
    this.saving = tracked;
    return tracked;
  }

  private async performSave(): Promise<boolean> {
    clearTimeout(this.saveTimer);
    if (!this.loaded || this.ephemeral || this.resetting !== null) return true;
    // How deep the snow lies now goes with the work, and into its thumbnail.
    const snow = this.artwork.snow;
    const fill = snow ? this.paper.snowFill : null;
    const settled = !!snow && fill !== null && Math.abs(fill - (snow.fill ?? 0)) > 0.02;
    if (snow && fill !== null) this.artwork = { ...this.artwork, snow: { ...snow, fill } };

    if (this.inkDirty) {
      const gen = this.editGen;
      let exp: SheetExport | null = null;
      try {
        exp = await this.paper.export();
      } catch (e) {
        console.warn('Ink export failed', e);
        return false;
      }
      if (!exp) return false;
      const work = this.artwork;
      const saved: Artwork = {
        ...work,
        inkWidth: exp.width,
        inkHeight: exp.height,
        updatedAt: Date.now(),
        replayable: isReplayable(exp.recording),
      };
      try {
        await store.saveInk(saved, exp.ink, exp.fine, exp.recording, exp.thumbnail);
        this.artwork =
          this.editGen === gen
            ? saved
            : { ...this.artwork, inkWidth: saved.inkWidth, inkHeight: saved.inkHeight, replayable: saved.replayable };
        if (this.editGen === gen) {
          this.inkDirty = false;
          this.metaDirty = false;
          this.thumbDirty = false;
        }
        return true;
      } catch (e) {
        console.warn('Ink not saved', e);
        return false;
      }
    }

    if (this.metaDirty || this.thumbDirty || settled) {
      const gen = this.editGen;
      const needThumb = this.thumbDirty || settled;
      const stored = store.works.find((w) => w.id === this.artwork.id);
      const base: Artwork =
        stored && this.artwork.replayable === undefined && stored.replayable !== undefined
          ? { ...this.artwork, replayable: stored.replayable }
          : this.artwork;
      const work = this.metaDirty ? { ...base, updatedAt: Date.now() } : base;
      this.artwork = work;
      try {
        const thumbnail = needThumb ? await this.paper.thumbnail() : null;
        await this.persistWorkMeta(work);
        if (thumbnail) await store.saveThumbnail(work, thumbnail);
        if (this.editGen === gen) {
          this.metaDirty = false;
          this.thumbDirty = false;
        }
        return true;
      } catch (e) {
        console.warn('Metadata not saved', e);
        return false;
      }
    }
    return true;
  }

  private scheduleAutosave() {
    clearTimeout(this.saveTimer);
    if (!this.ephemeral) this.saveTimer = window.setTimeout(this.autosave, 10_000);
    this.hooks.invalidate();
  }

  private markInkDirty() {
    if (this.resetting !== null || this.ephemeral) return;
    this.editGen++;
    this.inkDirty = true;
    this.metaDirty = true;
    this.thumbDirty = true;
    this.scheduleAutosave();
  }

  private markMetaDirty(visual: boolean) {
    if (this.resetting !== null || this.ephemeral) return;
    this.editGen++;
    this.metaDirty = true;
    if (visual) this.thumbDirty = true;
    this.scheduleAutosave();
  }

  // MARK: 恢复范例

  /** A sample work back as it came with the site, on the desk as it is: its ink is written again
   *  from the recording first, which takes a moment. */
  private async resetSample() {
    if (this.resetting !== null) return;
    this.resetting = 0;
    this.panel = null;
    this.inkDirty = false;
    this.metaDirty = false;
    this.thumbDirty = false;
    clearTimeout(this.saveTimer);
    this.paper.setPlacingCopybook(false);
    this.hooks.invalidate();
    const fresh = await store.resetSample(this.artwork, (p) => {
      this.resetting = p;
      this.hooks.invalidate();
    });
    if (fresh && !this.disposed) {
      this.artwork = fresh;
      this.paper.setPaper(findPaper(fresh.paperID));
      this.paper.setGuide(fresh.guide);
      this.paper.setDecor(fresh.decor);
      this.paper.setCopybookImage(null);
      // Before the sheet is laid out, so the drifts start as deep as the sample's.
      this.paper.setSnow(fresh.snow ? fresh.snow.size : null, fresh.snow?.fill ?? 0);
      await this.load();
      this.paper.resetZoom();
    }
    this.inkDirty = false;
    this.metaDirty = false;
    this.thumbDirty = false;
    clearTimeout(this.saveTimer);
    this.resetting = null;
    this.hooks.invalidate();
  }

  /** Saves once the hand has been off the sheet a while; never in the middle of a stroke. */
  private autosave = () => {
    if (this.disposed || this.ephemeral) return;
    if (this.paper.writing) this.saveTimer = window.setTimeout(this.autosave, 2000);
    else void this.save();
  };

  private update(next: Artwork) {
    const prev = this.artwork;
    this.artwork = next;
    let visual = false;
    if (next.paperID !== prev.paperID) {
      this.paper.setPaper(findPaper(next.paperID));
      visual = true;
    }
    if (JSON.stringify(next.guide) !== JSON.stringify(prev.guide)) {
      this.paper.setGuide(next.guide);
      visual = true;
    }
    if (JSON.stringify(next.copybook ?? null) !== JSON.stringify(prev.copybook ?? null)) {
      this.paper.setCopybook(next.copybook ?? null);
      visual = true;
    }
    this.markMetaDirty(visual);
  }

  /** Lays a new sheet with `lay`, crumpling the old one into the waste-paper basket on the way. */
  private changeSheet(lay: () => void) {
    const p = this.paper;
    const from = { ...p.sheetRect };
    const side = (r: Rect) => Math.round(Math.max(r.w, r.h) * Math.min(2, this.gfx.dpr));
    const motion = !this.swapping && p.ready && this.showSheet && from.w > 0 && !reducedMotion();
    const old = motion ? p.snapshot(side(from)) : null;
    lay();
    p.resetZoom();
    this.markInkDirty();
    const to = { ...p.sheetRect };
    const fresh = old ? p.snapshot(side(to)) : null;
    if (!old || !fresh) return;
    this.swapping = true;
    this.showSheet = false;
    this.hooks.invalidate();
    playPaperSwap({
      old,
      fresh,
      from,
      to,
      // Along the bottom in portrait, the dock: the basket stands on it.
      floor: this.layout && !this.layout.landscape ? this.layout.dock.y : undefined,
      onReveal: () => {
        this.showSheet = true;
        this.hooks.invalidate();
      },
      onDone: () => (this.swapping = false),
    });
  }

  undo() {
    if (this.closing || !this.paper.canUndo || this.paper.writing) return;
    this.paper.undo();
    this.markInkDirty();
  }

  redo() {
    if (this.closing || !this.paper.canRedo || this.paper.writing) return;
    this.paper.redo();
    this.markInkDirty();
  }

  /** Closes what is open; false when nothing was. */
  escape() {
    if (this.closing) return true;
    if (this.saveFailed) {
      this.saveFailed = null;
      return true;
    }
    if (this.confirmingClear || this.confirmingReset || this.resizing) {
      this.confirmingClear = false;
      this.confirmingReset = false;
      this.resizing = null;
      return true;
    }
    if (this.editingSheet) {
      this.editingSheet = null;
      return true;
    }
    if (this.panel) {
      this.panel = null;
      return true;
    }
    if (this.paper.placingCopybook) {
      this.paper.setPlacingCopybook(false);
      return true;
    }
    return false;
  }

  /** Hands a finished picture to the system share sheet, or downloads it. */
  private async deliver(blob: Blob) {
    this.panel = null;
    this.hooks.invalidate();
    await host.deliver(blob, `${this.artwork.title || '翰墨'}.png`, this.artwork.title);
  }

  /** Drains any in-flight save and verifies all pending edits are persisted before leaving. */
  private async flushBeforeExit(): Promise<boolean> {
    try {
      for (let guard = 0; guard < 4; guard++) {
        while (this.saving) {
          const prevOk = await this.saving;
          if (!prevOk && !this.inkDirty && !this.metaDirty && !this.thumbDirty) break;
        }
        if (!this.ephemeral && this.loaded && this.resetting === null) {
          const snow = this.artwork.snow;
          const fill = snow ? this.paper.snowFill : null;
          const settled = !!snow && fill !== null && Math.abs(fill - (snow.fill ?? 0)) > 0.02;
          if (this.inkDirty || this.metaDirty || this.thumbDirty || settled) {
            const ok = await this.save();
            if (!ok) return false;
            continue;
          }
        }
        return true;
      }
      return !this.inkDirty && !this.metaDirty && !this.thumbDirty;
    } catch (e) {
      console.warn('Save before exit failed', e);
      return false;
    }
  }

  private async replay() {
    if (this.closing) return;
    this.closing = true;
    this.saveFailed = null;
    this.panel = null;
    let ok = false;
    this.hooks.invalidate();
    try {
      ok = await this.flushBeforeExit();
    } finally {
      this.closing = false;
    }
    if (this.disposed) return;
    if (!ok) {
      this.saveFailed = 'replay';
      this.hooks.invalidate();
      return;
    }
    this.hooks.replay(this.artwork, this.paper.recorder.recording);
  }

  private async back() {
    if (this.closing) return;
    this.closing = true;
    this.saveFailed = null;
    this.panel = null;
    let ok = false;
    this.hooks.invalidate();
    try {
      ok = await this.flushBeforeExit();
    } finally {
      this.closing = false;
    }
    if (this.disposed) return;
    if (!ok) {
      this.saveFailed = 'close';
      this.hooks.invalidate();
      return;
    }
    this.hooks.close(this.artwork);
  }

  // MARK: Frames

  get active() {
    return this.paper.active || this.ink.stone.active || this.water.stone.active;
  }

  /** Moves the ink on and tells the compositor what changed. */
  step() {
    const p = this.paper;
    p.dpr = this.gfx.dpr;
    if (p.ready && p.active) {
      p.avoid = this.gfx.glassRegions();
      const res = p.step();
      if (res.full) this.gfx.report('paper', p.bounds);
      for (const r of res.rects) this.gfx.reportDevice('paper', r);
    }
    for (const [key, b] of [
      ['bowl.ink', this.ink],
      ['bowl.water', this.water],
    ] as const) {
      // A bowl steps at least once, even if its first frame comes late (a background tab).
      if (b.stone.active || !b.stepped) {
        b.stepped = true;
        b.stone.step();
        this.gfx.report(key, b.rect);
      }
    }
  }

  // MARK: Drawing

  build(ui: UI) {
    this.lastUI = ui;
    const desk = currentDesk();
    const look = desk.look;
    const L = deskLayout(ui.width, ui.height, this.headerButtons);
    this.layout = L;
    const s = this.session.get();
    this.paper.setArea(L.area, L.rest);

    ui.op({ kind: 'desk', key: 'desk', rect: { x: 0, y: 0, w: ui.width, h: ui.height }, material: desk.material, layout: { w: ui.width, h: ui.height }, name: 'desk' });

    if (this.hideChrome) {
      this.cursor.hide();
      if (this.paper.ready && this.showSheet) {
        ui.custom('paper', this.paper.sheetRect, this.paper.bounds, this.paper, `${this.paper.renderer.width}x${this.paper.renderer.height}`);
      }
      return;
    }

    // The sheet.
    if (this.error) {
      ui.text('gl-error', '这台设备无法运行纸面模拟', SERIF(17, 600), L.area.x + L.area.w / 2, L.area.y + L.area.h / 2 - 20, look.deskInk, { align: 'center' });
      ui.text('gl-error2', this.error, SERIF(13), L.area.x + L.area.w / 2, L.area.y + L.area.h / 2 + 8, alpha(look.deskInk, 0.7), { align: 'center', maxWidth: L.area.w - 40 });
    }
    // What the pen rubs out with, nothing while writing. Whole cells need guides on the sheet.
    this.paper.setRubber(s.erasing ? (s.eraserMode === 'cell' && this.artwork.guide.style !== 'none' ? { kind: 'cell' } : { kind: 'free', diameterCM: s.eraserSize }) : null);
    this.lookCursor();
    // The hairs keep moving when the hand stops (they catch up, ink seeps), so every frame.
    this.cursor.setPose(this.paper.brushPose);
    if (!this.brushInHand || !this.showSheet) this.cursor.hide();
    if (this.paper.ready && this.showSheet) {
      const sr = this.paper.sheetRect;
      ui.custom('paper', sr, this.paper.bounds, this.paper, `${this.paper.renderer.width}x${this.paper.renderer.height}`);
      const outline = this.paper.rubberOutline;
      if (outline) {
        ui.pushClip(L.area);
        ui.rect('rubber', outline.rect, outline.round ? outline.rect.w / 2 : 2, { fill: [1, 1, 1, 0.22], stroke: [0, 0, 0, 0.5], strokeWidth: 1.5 });
        ui.popClip();
      }
      this.copybookFrame(ui, L);
      ui.region({
        id: 'sheet',
        ...L.area,
        cursor: this.sheetCursor,
        onDown: (p) => {
          this.paper.onDown(p);
          this.follow(p, p.e.button === 0);
          return true;
        },
        onMove: (p) => {
          this.paper.onMove(p);
          this.follow(p, (p.e.buttons & 1) !== 0);
        },
        onUp: (p) => {
          this.paper.onUp(p);
          this.follow(p, false);
        },
        onCancel: (p) => {
          this.paper.onCancel(p);
          this.cursor.hide();
        },
        onHover: (p) => {
          this.paper.onHover(p);
          this.follow(p, false);
        },
        onWheel: (e) => this.paper.onWheel(e),
      });
    }

    this.buildDock(ui, L, desk, s);
    this.buildHeader(ui, L, desk);
    this.dryNotice(ui, L, look);
    this.placingBar(ui, L, look);
    this.buildPanels(ui, desk);
    if (this.closing) ui.region({ id: 'desk.closing', x: 0, y: 0, w: ui.width, h: ui.height, cursor: 'progress', onDown: () => true, onWheel: () => true });
  }

  /** The copybook's outline and handles while it is being placed: corners size it, the knob above turns it. */
  private copybookFrame(ui: UI, L: DeskLayout) {
    const f = this.paper.placingCopybook ? this.paper.copybookFrame : null;
    if (!f) return;
    const line: [number, number, number, number] = [BLUE[0], BLUE[1], BLUE[2], 0.95];
    ui.pushClip(L.area);
    ui.rect('copy.frame', { x: f.cx - f.w / 2, y: f.cy - f.h / 2, w: f.w, h: f.h }, 0, { stroke: line, strokeWidth: 1.5, rotate: f.rotation });
    // The knob's stem, from the middle of the top edge.
    const top = { x: (f.corners[0].x + f.corners[1].x) / 2, y: (f.corners[0].y + f.corners[1].y) / 2 };
    const stem = Math.hypot(f.knob.x - top.x, f.knob.y - top.y);
    ui.rect('copy.stem', { x: (top.x + f.knob.x) / 2 - 0.75, y: (top.y + f.knob.y) / 2 - stem / 2, w: 1.5, h: stem }, 0, { fill: line, rotate: f.rotation });
    const dot = (key: string, p: { x: number; y: number }, r: number) =>
      ui.rect(key, { x: p.x - r, y: p.y - r, w: 2 * r, h: 2 * r }, r, { fill: [1, 1, 1, 1], stroke: line, strokeWidth: 1.5, shadow: { dx: 0, dy: 1, blur: 3, color: [0, 0, 0, 0.25] } });
    f.corners.forEach((c, i) => dot(`copy.corner.${i}`, c, 6.5));
    dot('copy.knob', f.knob, 7.5);
    ui.popClip();
  }

  /** While the copybook is being placed: what the hand can do, and the way out. */
  private placingBar(ui: UI, L: DeskLayout, look: Desk['look']) {
    if (!this.paper.placingCopybook) return;
    const style = SANS(13);
    const room = L.area.w - 24;
    const done = button(ui, 'place.done', 0, 0, '完成', 'primary', look, () => {}, { dry: true });
    const hints = ['拖动移动 · 拖四角缩放 · 拖上方圆点旋转 · 双指缩放旋转', '拖动移动 · 四角缩放 · 圆点旋转', ''];
    const label = hints.find((t) => ui.sprites.measure(t, style).width + done + 16 + 12 + 6 <= room) ?? '';
    const tw = label ? ui.sprites.measure(label, style).width + 12 : 0;
    const w = 16 + tw + done + 6, h = 52;
    const x = L.area.x + (L.area.w - w) / 2, y = L.area.y + L.area.h - h - 18;
    const bg: [number, number, number, number] = look.night ? [0.12, 0.12, 0.13, 0.94] : [1, 1, 1, 0.96];
    ui.rect('place.bg', { x, y, w, h }, h / 2, { fill: bg, shadow: { dx: 0, dy: 3, blur: 10, color: [0, 0, 0, 0.2] } });
    // A press on the bar is not one on the sheet under it.
    ui.region({ id: 'place.bar', x, y, w, h, cursor: 'default', onDown: () => true });
    if (label) ui.text('place.tx', label, style, x + 16, y + h / 2 - 9, look.night ? [1, 1, 1, 0.9] : [0, 0, 0, 0.8]);
    button(ui, 'place.done', x + 16 + tw, y + 6, '完成', 'primary', look, () => this.paper.setPlacingCopybook(false));
  }

  /** Where the sheet lies (or will lie, before it is loaded). */
  sheetRect(width: number, height: number): Rect {
    if (this.paper.ready) return this.paper.sheetRect;
    const L = deskLayout(width, height, this.headerButtons);
    return PaperScene.restingRect(L.rest, this.artwork.widthCM, this.artwork.heightCM);
  }

  /** How many buttons the header holds: a sample can be put back as well. */
  private get headerButtons() {
    return HEADER_BUTTONS + (store.isSample(this.artwork) ? 1 : 0);
  }

  /** Where the header's buttons end, down from the top of the window. */
  private headerBottom = 56;

  private buildHeader(ui: UI, L: DeskLayout, desk: Desk) {
    const look = desk.look;
    const { y, right, rows, perRow, pitch } = L.header;
    let x = L.header.x;
    // Behind the row, so the gaps between the buttons keep a plain arrow rather than flicking to
    // the brush over the sheet beneath. A mouse press there does nothing; a pen still writes.
    const zoomed = this.paper.zoomed;
    const sample = store.isSample(this.artwork);
    const first = x;
    const buttonsEnd = x + this.headerButtons * 52;
    let placed = 0;
    this.headerBottom = L.header.bottom;
    const tw = Math.min(320, right - (zoomed ? 56 : 0) - buttonsEnd - 6);
    ui.region({
      id: 'h.strip',
      x: L.area.x,
      y: 0,
      w: (zoomed || rows > 1 ? right : buttonsEnd + 6 + Math.max(0, tw)) - L.area.x,
      h: y + rows * 52,
      cursor: 'default',
      onDown: (p) => p.e.pointerType === 'mouse',
    });
    const btn = (key: string, icon: string, label: string, onClick: (() => void) | undefined, opts: { disabled?: boolean; panel?: Panel } = {}) => {
      const bx = first + (placed % perRow) * pitch, by = y + Math.floor(placed / perRow) * 52;
      placed++;
      resetTip(ui, key);
      if (opts.panel) this.panelFrom.set(opts.panel, { key, icon, rect: { x: bx, y: by, w: 44, h: 44 } });
      glassButton(ui, key, {
        x: bx,
        y: by,
        icon,
        look,
        label,
        hidden: this.turnedIntoPanel(key),
        disabled: opts.disabled,
        active: !!opts.panel && this.panel === opts.panel,
        onClick: () => {
          this.anchor = { x: bx, y: by, w: 44, h: 44 };
          if (opts.panel) {
            // The share panel makes a fresh preview each time it opens.
            if (opts.panel === 'share' && this.panel !== 'share') ui.forget('sharepanel');
            this.panel = this.panel === opts.panel ? null : opts.panel;
          } else onClick?.();
        },
      });
      x += 52;
    };
    btn('h.back', 'back', '返回作品集', () => void this.back());
    btn('h.undo', 'undo', '撤销 (⌘Z)', () => this.undo(), { disabled: !this.paper.canUndo });
    btn('h.redo', 'redo', '重做 (⇧⌘Z)', () => this.redo(), { disabled: !this.paper.canRedo });
    btn('h.share', 'share', '分享或保存图片', undefined, { panel: 'share' });
    btn('h.replay', 'replay', '书写回放', () => void this.replay(), { disabled: !this.paper.canReplay });
    btn('h.new', 'newSheet', '换一张新纸', () => (this.confirmingClear = true));
    if (sample) btn('h.reset', 'restore', '恢复范例', () => (this.confirmingReset = true));
    btn('h.copy', 'copybook', '字帖：铺一张图片照着写', undefined, { panel: 'copybook' });
    btn('h.desk', 'desk', '书桌：桌面材质', undefined, { panel: 'desk' });
    btn('h.pen', 'pen', '笔：压感灵敏度、防抖', undefined, { panel: 'pen' });
    if (rows === 1 && tw >= 80) textField(ui, 'title', {
      x: x + 6,
      y,
      w: tw,
      h: 44,
      value: this.artwork.title,
      placeholder: '作品名',
      style: SERIF(18, 600),
      color: look.deskInk,
      look,
      onChange: (v) => this.update({ ...this.artwork, title: v }),
    });
    if (zoomed) glassButton(ui, 'h.zoom', { x: right - 44, y, icon: 'shrink', look, label: '还原缩放', onClick: () => this.paper.resetZoom() });
  }

  private buildDock(ui: UI, L: DeskLayout, desk: Desk, s: ReturnType<DeskSession['get']>) {
    const look = desk.look;
    const d = L.dock;
    // Frosted and tinted, so the ink on the sheet behind does not fight the bowls and brushes.
    ui.glass('dock', d, 30, 'clear', look.night, { blur: 12, tint: look.night ? [0.13, 0.13, 0.14, 0.5] : [0.97, 0.965, 0.95, 0.5] });
    ui.pushClip(d);
    let bowl = L.bowl;
    const placeBowl = (b: BowlDrawable, key: string, x: number, y: number) => {
      b.rect = { x, y, w: bowl, h: bowl };
      b.stone.locate = (e) => [(e.clientX - x) / bowl, (e.clientY - y) / bowl];
      ui.custom(key, b.rect, b.rect, b, `${bowl}`);
      const st = b.stone;
      ui.region({
        id: key,
        x,
        y,
        w: bowl,
        h: bowl,
        circle: true,
        cursor: this.brushCursor,
        onDown: (p) => {
          st.onDown(p.e);
          this.follow(p, p.e.button === 0, b);
        },
        onMove: (p) => {
          st.onMove(p.e);
          this.follow(p, (p.e.buttons & 1) !== 0, b);
        },
        onUp: (p) => {
          st.onUp(p.e);
          const insideBowl = Math.hypot(p.x - (x + bowl / 2), p.y - (y + bowl / 2)) <= bowl / 2;
          if (!insideBowl) st.onLeave(p.e);
          this.follow(insideBowl ? p : null, false, b);
        },
        onCancel: (p) => {
          st.onUp(p.e);
          st.onLeave(p.e);
          this.cursor.hide();
        },
        onHover: (p) => {
          if (p) st.onMove(p.e);
          else st.onLeave({ pointerId: -1 } as PointerEvent);
          this.follow(p, false, b);
        },
      });
    };
    const rim = (key: string, bx: number, by: number, icon: string, label: string, onClick: () => void, panel?: Panel) => {
      resetTip(ui, key);
      // Smaller on a small bowl, so that most of the bowl is still there to dip in.
      const rs = bowl < 64 ? 28 : 36, ro = bowl - rs + 4;
      if (panel) this.panelFrom.set(panel, { key, icon, rect: { x: bx + ro, y: by + ro, w: rs, h: rs } });
      glassButton(ui, key, {
        x: bx + ro,
        y: by + ro,
        size: rs,
        icon,
        look,
        label,
        hidden: this.turnedIntoPanel(key),
        active: !!panel && this.panel === panel,
        onClick: () => {
          if (panel) {
            this.anchor = { x: bx + ro, y: by + ro, w: rs, h: rs };
            this.panel = this.panel === panel ? null : panel;
          } else onClick();
        },
      });
    };

    const pad = 14;
    const { metrics, itemH, gap: brushGap, height: brushesH } = brushRest(L.scale);
    const slide = 46 * L.scale;

    if (L.landscape) {
      const cx = d.x + d.w / 2;
      let y = d.y + pad;
      const bx = cx - bowl / 2;
      placeBowl(this.ink, 'bowl.ink', bx, y);
      const inkY = y;
      y += bowl + 10;
      placeBowl(this.water, 'bowl.water', bx, y);
      const waterY = y;
      y += bowl + 10 + 6;
      this.gauge(ui, d.x + pad, y, d.w - 2 * pad, look, s);
      y += 20 + 10;
      const stackW = bowl - 32, stackH = stackW / Math.SQRT2;
      const cornerH = stackH + 32 + 4 + 16;
      const left = d.y + d.h - pad - y - cornerH - 10;
      const spare = Math.max(0, left - brushesH);
      const brushY = y + spare / 2;
      this.brushes(ui, d.x + d.w - pad + 28, brushY, true, L, look, s, metrics, itemH, brushGap, slide);
      this.paperCorner(ui, cx, d.y + d.h - pad - cornerH, bowl, stackW, stackH, true, look);
      rim('rim.ink', bx, inkY, 'palette', '墨：颜色、浓淡、风干速度', () => {}, 'ink');
      rim('rim.water', bx, waterY, 'refresh', '换一盂清水', () => this.session.changeWater());
    } else {
      const cy = d.y + d.h / 2;
      const longest = Math.max(...metrics.map((m) => m.length + m.ferrule + 26 * L.scale)) + slide + 19 + 34;
      const tips = d.x + d.w + 14 - longest;
      // The brushes lie against the right end as they do in landscape, their handles running off
      // the dock's edge.
      this.brushes(ui, d.x + d.w - pad + 28, cy - brushesH / 2, true, L, look, s, metrics, itemH, brushGap, slide);
      const gaugeW = 24;
      if (pad + 2 * (bowl + 16) + gaugeW + 16 + 70 + 8 > tips - d.x) {
        // No room for the bowls, the gauge and the paper in a row before the brushes (a phone held
        // upright): they go one over the other in what is left beside them, the bowls side by side.
        const x = d.x + pad, colW = Math.max(96, tips - 8 - x);
        // The paper without its size written under it: the height goes to the bowls, which are
        // what a finger has to find.
        const cornerMin = 44 + 26;
        bowl = Math.max(44, Math.min((colW - 12) / 2, d.h - 2 * pad - 32 - cornerMin, 120));
        let stackW = Math.min(colW - 44, bowl * 1.25), stackH = stackW / Math.SQRT2;
        const stackRoom = d.h - 2 * pad - bowl - 32 - 26;
        if (stackH > stackRoom) {
          stackH = Math.max(28, stackRoom);
          stackW = stackH * Math.SQRT2;
        }
        const bowlsW = 2 * bowl + 12;
        const bx = x + (colW - bowlsW) / 2;
        let y = d.y + Math.max(pad, (d.h - (bowl + 32 + stackH + 26)) / 2);
        placeBowl(this.ink, 'bowl.ink', bx, y);
        placeBowl(this.water, 'bowl.water', bx + bowl + 12, y);
        const by = y;
        y += bowl + 10;
        this.gauge(ui, x, y, colW, look, s);
        y += 22;
        this.paperCorner(ui, x + colW / 2, y, colW, stackW, stackH, true, look, false);
        rim('rim.ink', bx, by, 'palette', '墨：颜色、浓淡、风干速度', () => {}, 'ink');
        rim('rim.water', bx + bowl + 12, by, 'refresh', '换一盂清水', () => this.session.changeWater());
      } else {
        let x = d.x + pad;
        const by = cy - bowl / 2;
        placeBowl(this.ink, 'bowl.ink', x, by);
        const inkX = x;
        x += bowl + 16;
        placeBowl(this.water, 'bowl.water', x, by);
        const waterX = x;
        x += bowl + 16;
        const cornerH = bowl + 30;
        const stackH = cornerH - 52, stackW = stackH / Math.SQRT2;
        const cornerW = Math.max(stackW + 32, 70);
        // Standing up beside the bowls, so the brushes get the width.
        this.gaugeColumn(ui, x, by, gaugeW, bowl, look, s);
        x += gaugeW + 16;
        // The paper sits between the gauge and the brushes' tips.
        this.paperCorner(ui, Math.max(x + cornerW / 2, (x + tips) / 2), cy - cornerH / 2, cornerH, stackW, stackH, false, look);
        rim('rim.ink', inkX, by, 'palette', '墨：颜色、浓淡、风干速度', () => {}, 'ink');
        rim('rim.water', waterX, by, 'refresh', '换一盂清水', () => this.session.changeWater());
      }
    }
    ui.popClip();
  }

  /** Shown for a while after the pen tries to write with no ink on the brush. */
  private dryNotice(ui: UI, L: DeskLayout, look: Desk['look']) {
    const shown = now() - this.dryAt < 2.4;
    if (shown) ui.wantsFrame = true;
    const a = ui.spring('dry.fade', shown ? 1 : 0, { stiffness: 260, damping: 26 });
    if (a < 0.01) return;
    const label = '笔上已经没有墨了，先去蘸墨吧';
    const style = SERIF(15, 600, 1);
    const w = ui.sprites.measure(label, style).width + 36;
    const h = 40;
    const x = L.area.x + (L.area.w - w) / 2;
    const y = this.headerBottom + 12 - (1 - a) * 10;
    const bg: [number, number, number, number] = look.night ? [0.12, 0.12, 0.13, 0.92] : [1, 1, 1, 0.95];
    ui.rect('dry.bg', { x, y, w, h }, h / 2, { fill: [bg[0], bg[1], bg[2], bg[3] * a], shadow: { dx: 0, dy: 3, blur: 10, color: [0, 0, 0, 0.2 * a] } });
    ui.text('dry.tx', label, style, x + 18, y + (h - 15) / 2 - 2, look.night ? [1, 1, 1, 0.92] : [0, 0, 0, 0.82], { opacity: a });
  }

  /** How much ink the brush is carrying. Above the mark the brush is over-full and will blot. */
  private gauge(ui: UI, x: number, y: number, w: number, look: Desk['look'], s: ReturnType<DeskSession['get']>) {
    const lw = deskText(ui, 'gauge.label', '含墨', SERIF(11, 500, 2), x, y + 3, look, { opacity: look.night ? 0.62 : 0.7 });
    const tx = x + lw + 8, tw = Math.max(10, w - lw - 8);
    ui.rect('gauge.track', { x: tx, y: y + 4, w: tw, h: 12 }, 6, { fill: alpha(look.deskInk, 0.2) });
    const load = ui.spring('gauge.load', s.load, { stiffness: 200, damping: 28 });
    const c = s.ink.color.rgb;
    if (load > 0.005) ui.rect('gauge.fill', { x: tx, y: y + 4, w: Math.max(12, tw * Math.min(1, load)), h: 12 }, 6, { fill: [c.r, c.g, c.b, 1], stroke: [1, 1, 1, 0.25], strokeWidth: 0.5 });
    ui.rect('gauge.mark', { x: tx + tw * 0.8, y: y + 4, w: 1, h: 12 }, 0, { fill: [1, 1, 1, 0.45] });
  }

  /** The same standing up, filling from the bottom, with the label written down above it. */
  private gaugeColumn(ui: UI, x: number, y: number, w: number, h: number, look: Desk['look'], s: ReturnType<DeskSession['get']>) {
    const cx = x + w / 2;
    const style = SERIF(11, 500);
    const opacity = look.night ? 0.62 : 0.7;
    deskText(ui, 'gauge.label', '含', style, cx, y, look, { align: 'center', opacity });
    deskText(ui, 'gauge.label2', '墨', style, cx, y + 15, look, { align: 'center', opacity });
    const ty = y + 36, th = Math.max(10, h - 36);
    ui.rect('gauge.track', { x: cx - 6, y: ty, w: 12, h: th }, 6, { fill: alpha(look.deskInk, 0.2) });
    const load = ui.spring('gauge.load', s.load, { stiffness: 200, damping: 28 });
    const c = s.ink.color.rgb;
    const fh = Math.max(12, th * Math.min(1, load));
    if (load > 0.005) ui.rect('gauge.fill', { x: cx - 6, y: ty + th - fh, w: 12, h: fh }, 6, { fill: [c.r, c.g, c.b, 1], stroke: [1, 1, 1, 0.25], strokeWidth: 0.5 });
    ui.rect('gauge.mark', { x: cx - 6, y: ty + th * 0.2, w: 12, h: 1 }, 0, { fill: [1, 1, 1, 0.45] });
  }

  /** The brushes, laid so that only their heads reach in from the edge, and the rubber after them. The one in use sits further out. */
  private brushes(
    ui: UI,
    edge: number,
    top: number,
    fromRight: boolean,
    L: DeskLayout,
    look: Desk['look'],
    s: ReturnType<DeskSession['get']>,
    metrics: ReturnType<typeof brushMetrics>[],
    itemH: number[],
    gap: number,
    slide: number,
  ) {
    const ink = this.session.brushState.inkRGB;
    if (!this.paper.writing) this.shownBrushLoad = s.load;
    let y = top;
    BRUSHES.forEach((kind, i) => {
      const m = metrics[i];
      // With the rubber in the hand, every brush is back on the rest.
      const selected = kind.id === s.brush.id && !s.erasing;
      const key = `brush.${kind.id}`;
      const out = ui.spring(`${key}.slide`, selected ? 0 : slide, { stiffness: 260, damping: 20 });
      const nameStyle = SERIF(11, selected ? 700 : 400, 1);
      const nameW = ui.sprites.measure(kind.name, nameStyle).width;
      const headW = m.length + m.ferrule + 26 * L.scale + slide;
      const headH = m.diameter + 8;
      const w = 10 + nameW + 9 + headW;
      const h = itemH[i];
      // A long brush keeps its name inside the dock and runs off the far side instead.
      const x0 = (fromRight ? Math.max(edge - w, L.dock.x + 4) : edge) + out;
      const cy = y + h / 2;
      deskText(ui, `${key}.name`, kind.name, nameStyle, x0 + 10, cy - 8, look, { opacity: selected ? 0.95 : 0.55 });
      const sprite = brushSprite(ui, kind, headW, headH, {
        ink,
        load: selected ? this.shownBrushLoad : 0,
        scale: L.scale,
        shadow: selected ? [5, 10, 7, 0.45] : [2, 3, 2.5, 0.5],
      });
      ui.sprite(`${key}.head`, sprite, x0 + 10 + nameW + 9, cy - headH / 2);
      const rect = { x: x0, y, w, h };
      ui.region({
        id: key,
        ...rect,
        cursor: 'pointer',
        onClick: () => {
          if (s.erasing) {
            this.session.setErasing(false);
            this.session.setBrush(kind);
          } else if (selected) {
            this.anchor = rect;
            this.panel = 'brush';
          } else this.session.setBrush(kind);
        },
      });
      y += h + gap;
    });

    // The rubber: the first touch picks it up; a touch while it is in the hand opens its settings.
    // Taking a brush from the rest puts it down.
    {
      const rm = rubberMetrics(L.scale);
      const selected = s.erasing;
      const key = 'brush.rubber';
      const out = ui.spring(`${key}.slide`, selected ? 0 : slide, { stiffness: 260, damping: 20 });
      const nameStyle = SERIF(11, selected ? 700 : 400, 1);
      const nameW = ui.sprites.measure('橡皮', nameStyle).width;
      const headW = rm.bare + 66 * L.scale + slide;
      const headH = rm.thickness + 8;
      const w = 10 + nameW + 9 + headW;
      const h = itemH[BRUSHES.length];
      const x0 = (fromRight ? Math.max(edge - w, L.dock.x + 4) : edge) + out;
      const cy = y + h / 2;
      deskText(ui, `${key}.name`, '橡皮', nameStyle, x0 + 10, cy - 8, look, { opacity: selected ? 0.95 : 0.55 });
      const sprite = rubberSprite(ui, headW, headH, { scale: L.scale, shadow: selected ? [5, 10, 7, 0.45] : [2, 3, 2.5, 0.5] });
      ui.sprite(`${key}.head`, sprite, x0 + 10 + nameW + 9, cy - headH / 2);
      const rect = { x: x0, y, w, h };
      ui.region({
        id: key,
        ...rect,
        cursor: 'pointer',
        onClick: () => {
          // Asked at the moment of the click: two clicks may land before the next frame.
          if (this.session.get().erasing) {
            this.anchor = rect;
            this.panel = this.panel === 'eraser' ? null : 'eraser';
          } else this.session.setErasing(true);
        },
      });
    }
  }

  private paperCorner(ui: UI, cx: number, top: number, size: number, stackW: number, stackH: number, landscape: boolean, look: Desk['look'], sized = true) {
    const paper = findPaper(this.artwork.paperID);
    const scy = top + 16 + stackH / 2;
    const rot = [-8, 6, -4, 3, 0], dx = [-7, 7, -4, 4, 0], dy = [6, -5, 5, -3, 0];
    rot.forEach((r, i) => {
      const k = 0.95 + i * 0.012;
      ui.rect(`stack.${i}`, { x: cx - stackW / 2 + dx[i], y: scy - stackH / 2 + dy[i], w: stackW, h: stackH }, 2, {
        fill: [paper.tint.r * k, paper.tint.g * k, paper.tint.b * k, 1],
        stroke: [0, 0, 0, 0.07],
        strokeWidth: 0.5,
        shadow: { dx: 0, dy: 1, blur: 1.5, color: [0, 0, 0, 0.12] },
        rotate: (r * Math.PI) / 180,
      });
    });
    ui.text('stack.name', paper.name, SERIF(13, 500), cx, scy - 9, paper.flecks > 0 ? [0.95, 0.8, 0.4, 1] : [0, 0, 0, 0.42], { align: 'center' });
    if (sized) deskText(ui, 'stack.size', `${this.artwork.widthCM}×${this.artwork.heightCM}`, SERIF(11, 500, 2), cx, scy + stackH / 2 + 20, look, { align: 'center', opacity: 0.65 });
    const rect = landscape ? { x: cx - size / 2, y: top, w: size, h: stackH + (sized ? 52 : 26) } : { x: cx - Math.max(stackW + 32, 70) / 2, y: top, w: Math.max(stackW + 32, 70), h: size };
    ui.region({
      id: 'paper-corner',
      ...rect,
      cursor: 'pointer',
      onClick: () => {
        this.anchor = rect;
        this.panel = null;
        const a = this.artwork;
        this.editingSheet = { paperID: a.paperID, widthCM: a.widthCM, heightCM: a.heightCM, guide: fullGuide(a.guide) };
      },
    });
  }

  /** True while a panel opened from glass button `key` shows: the panel is the button now. */
  private turnedIntoPanel(key: string) {
    for (const [p, f] of this.panelFrom) if (f.key === key && (this.panelShown.get(p) ?? 0) > 0) return true;
    return false;
  }

  private buildPanels(ui: UI, desk: Desk) {
    const look = desk.look;
    const close = () => (this.panel = null);
    // Panels opened from a glass button grow out of it (and go back into it); the rest pop up by
    // what opened them.
    const morphs: Panel[] = ['share', 'desk', 'pen', 'ink', 'copybook'];
    const pop = (p: Panel, width: number, content: Content, side?: 'left', maxHeight?: number) => {
      const from = morphs.includes(p) ? this.panelFrom.get(p) : undefined;
      const anchor = from?.rect ?? this.anchor;
      const shown = popover(ui, `pop.${p}`, {
        open: this.panel === p,
        anchor,
        width,
        look,
        onClose: close,
        content,
        side,
        maxHeight,
        morph: from ? { radius: anchor.w / 2, icon: from.icon, iconSize: anchor.w >= 40 ? 20 : 17, place: 'below' } : undefined,
      });
      this.panelShown.set(p, shown);
    };

    const hasGuides = this.artwork.guide.style !== 'none';
    pop(
      'share',
      340,
      sharePanel(
        ui,
        'sharepanel',
        {
          hasGuides,
          hasCopybook: !!this.artwork.copybook && !this.artwork.copybook.hidden && this.paper.renderer.hasCopybookImage,
          hasEffects: this.paper.hasSnow,
          picture: (maxSide, guides, paper, copybook, effects) => this.paper.picture(maxSide, guides, 'image/png', paper, copybook, effects),
          deliver: (blob) => this.deliver(blob),
        },
        look,
        this.hooks.invalidate,
      ),
    );
    pop(
      'copybook',
      340,
      copybookPanel(
        ui,
        'copybookpanel',
        {
          copybook: this.paper.renderer.hasCopybookImage ? (this.artwork.copybook ?? null) : null,
          busy: this.readingCopybook,
          failed: this.copybookFailed,
          pick: () => this.pickCopybook(),
          change: (c) => this.setCopybook(c),
          place: () => {
            const c = this.artwork.copybook;
            if (!c) return;
            if (c.hidden) this.setCopybook({ ...c, hidden: false });
            this.panel = null;
            this.paper.setPlacingCopybook(true);
          },
          fit: () => {
            const c = this.artwork.copybook;
            if (c) this.setCopybook({ ...c, cx: 0.5, cy: 0.5, rotation: 0, hidden: false, width: Math.min(1, this.artwork.heightCM / this.artwork.widthCM / c.aspect) });
          },
          remove: () => this.removeCopybook(),
        },
        look,
      ),
    );
    pop('eraser', 340, eraserPanel(ui, 'eraserpanel', this.session, hasGuides, look), 'left');
    pop('desk', 380, deskPanel(ui, 'deskpanel', desk));
    pop('pen', 340, penPanel(ui, 'penpanel', this.session, look));
    pop('ink', 340, inkPanel(ui, 'inkpanel', this.session, look));
    pop('brush', 340, brushPanel(ui, 'brushpanel', this.session, look), 'left');
    const sheet = this.editingSheet;
    const resized = !!sheet && (sheet.widthCM !== this.artwork.widthCM || sheet.heightCM !== this.artwork.heightCM);
    sheetEditor(ui, 'sheet', {
      open: !!sheet,
      title: '换纸',
      spec: sheet ?? { paperID: this.artwork.paperID, widthCM: this.artwork.widthCM, heightCM: this.artwork.heightCM, guide: this.artwork.guide },
      onChange: (next) => (this.editingSheet = next),
      desk,
      confirm: resized ? '换新纸' : '完成',
      warning: resized ? '尺寸改了：会换一张新纸，纸上的字迹清空。' : null,
      onCancel: () => (this.editingSheet = null),
      onConfirm: () => {
        if (!sheet) return;
        if (resized) {
          this.resizing = sheet;
          return;
        }
        this.editingSheet = null;
        this.update({ ...this.artwork, paperID: sheet.paperID, guide: { ...sheet.guide } });
      },
    });

    dialog(ui, 'confirm-clear', {
      open: this.confirmingClear,
      title: '换一张新纸？',
      message: '当前字迹会被清空，可以撤销。',
      look,
      onClose: () => (this.confirmingClear = false),
      buttons: [
        { label: '取消', role: 'cancel', onClick: () => (this.confirmingClear = false) },
        {
          label: '换新纸',
          role: 'destructive',
          onClick: () => {
            this.confirmingClear = false;
            this.changeSheet(() => this.paper.clearSheet());
          },
        },
      ],
    });
    dialog(ui, 'confirm-reset', {
      open: this.confirmingReset,
      title: '恢复成范例原样？',
      message: '纸张、尺寸、格子、装饰和字迹都回到范例原来的样子，之后写的和改的都会丢掉。',
      look,
      onClose: () => (this.confirmingReset = false),
      buttons: [
        { label: '取消', role: 'cancel', onClick: () => (this.confirmingReset = false) },
        {
          label: '恢复范例',
          role: 'destructive',
          onClick: () => {
            this.confirmingReset = false;
            void this.resetSample();
          },
        },
      ],
    });
    dialog(ui, 'resetting', {
      open: this.resetting !== null,
      title: '正在恢复范例…',
      message: `${Math.round((this.resetting ?? 1) * 100)}%`,
      look,
      onClose: () => {},
      buttons: [],
      width: 260,
    });
    dialog(ui, 'confirm-resize', {
      open: !!this.resizing,
      title: '换纸会清空当前纸上的字迹',
      look,
      onClose: () => (this.resizing = null),
      buttons: [
        { label: '取消', role: 'cancel', onClick: () => (this.resizing = null) },
        {
          label: '换新纸',
          role: 'destructive',
          onClick: () => {
            const r = this.resizing!;
            this.resizing = null;
            this.editingSheet = null;
            this.panel = null;
            this.changeSheet(() => {
              const prev = this.artwork;
              this.artwork = { ...prev, paperID: r.paperID, widthCM: r.widthCM, heightCM: r.heightCM, guide: { ...r.guide } };
              if (r.paperID !== prev.paperID) this.paper.setPaper(findPaper(r.paperID));
              this.paper.setGuide(r.guide);
              this.paper.layOut(r.widthCM, r.heightCM, null);
            });
          },
        },
      ],
    });
    dialog(ui, 'save-failed', {
      open: this.saveFailed !== null,
      title: '保存未成功',
      message: '当前改动未能写入本地存储（可能空间不足或存储受限）。你可以重试保存，或先导出图片以免丢失。',
      look,
      onClose: () => (this.saveFailed = null),
      buttons: [
        {
          label: '导出图片',
          role: 'cancel',
          onClick: () => {
            this.saveFailed = null;
            const shareFrom = this.panelFrom.get('share');
            if (shareFrom) this.anchor = shareFrom.rect;
            this.lastUI?.forget('sharepanel');
            this.panel = 'share';
          },
        },
        ...(this.saveFailed === 'close'
          ? [
              {
                label: '放弃并退出',
                role: 'destructive' as const,
                onClick: () => {
                  this.saveFailed = null;
                  if (!this.disposed) this.hooks.close(this.artwork);
                },
              },
            ]
          : []),
        {
          label: '重试保存',
          role: 'primary',
          onClick: () => {
            const intent = this.saveFailed;
            this.saveFailed = null;
            if (intent === 'replay') void this.replay();
            else void this.back();
          },
        },
      ],
    });
  }

  /** The time the last frame was drawn, for the idle check. */
  static now = now;
}
