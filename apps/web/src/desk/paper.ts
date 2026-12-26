// Port of apps/ios/Hanmo/Ink/PaperCanvasView.swift for the shared canvas: the sheet laid in its
// area of the desk, pointer input (pen, touch, mouse), pinch / wheel zoom, and the parts of the
// sheet that changed each frame, for the compositor to redraw.
import {
  DEMO_SUITE,
  DemoPlayer,
  InkPlayer,
  InkRecorder,
  clampCopybook,
  simulationSize,
  StrokeEngine,
  type BrushSample,
  type BrushState,
  type Copybook,
  type Decor,
  type GuideConfig,
  type InkRecording,
  type PaperKind,
} from '@hanmo/core';
import { formats, PaperRenderer, penTilt, SnowLayer, Target, type Box, type GL, type IRect } from '@hanmo/render';
import type { Drawable, Rect } from '../gfx/compositor';
import { decorPicture } from './decor';
import type { PEvent } from '../gfx/ui';

/** Sim budget for browsers: six RGBA16F textures of this many pixels are kept. */
export const WEB_SIM_PIXELS = 2_500_000;

const now = () => performance.now() / 1000;

export interface PaperEvents {
  onHistory?: () => void;
  onStrokeEnd?: () => void;
  /** The sheet wants frames. */
  onWake?: () => void;
  /** The pen is writing with a brush that has no ink left on it. */
  onDry?: () => void;
  /** The copybook was moved, sized or turned by hand on the sheet. */
  onCopybook?: (c: Copybook) => void;
}

/** What a press on the sheet does to the copybook while it is being placed. */
type Grip = 'move' | 'size' | 'turn';

/** Where the copybook lies on the page (CSS px), for drawing its frame and handles. */
export interface CopybookFrame {
  cx: number;
  cy: number;
  w: number;
  h: number;
  rotation: number;
  corners: { x: number; y: number }[];
  /** The handle that turns it, standing off its top edge. */
  knob: { x: number; y: number };
}

const KNOB_OFF = 30;
/** Within this of a quarter turn, a turn by hand settles on it. */
const TURN_SNAP = (3 * Math.PI) / 180;

export function snapTurn(angle: number) {
  const quarter = Math.PI / 2;
  const near = Math.round(angle / quarter) * quarter;
  return Math.abs(angle - near) < TURN_SNAP ? near : angle;
}

/** What the pen rubs out with: a round rubber of a given size on the paper, or whole guide cells. */
export type Rubber = { kind: 'free'; diameterCM: number } | { kind: 'cell' };

export interface SheetExport {
  ink: Uint16Array;
  fine: ArrayBuffer;
  /** How the ink was written. */
  recording: InkRecording;
  width: number;
  height: number;
  thumbnail: Blob | null;
}

export class PaperScene implements Drawable {
  readonly renderer: PaperRenderer;
  private engine: StrokeEngine;
  /** Keeps step with the undo history, so the writing can be played back. */
  readonly recorder = new InkRecorder();
  /** Set while the sheet plays a recording instead of taking the pen. */
  private player: InkPlayer | null = null;
  private playbackPaused = false;
  playbackSpeed = 1;
  private playSimClock = 0;
  zoom = 1;
  private pan = { x: 0, y: 0 };
  /** The part of the desk the sheet lies in, CSS px. */
  area: Rect = { x: 0, y: 0, w: 1, h: 1 };
  private rest: Rect = this.area;
  dpr = 1;
  private drawingPointer: number | null = null;
  private pencilSeen = false;
  private strokeHasSnapshot = false;
  private strokeSavedLoad = 0;
  private eraserOpened = false;
  private demo: DemoPlayer | null = null;
  private touches = new Map<number, { x: number; y: number }>();
  private pinch: { dist: number; mid: { x: number; y: number } } | null = null;
  private lastFrame = 0;
  private lastActivity = 0;
  private lastInput = 0;
  private lastDamp = 0;
  private needsFull = true;
  private drawnHover: [number, number, number, number] = [0, 0, 0, 0];
  private disposed = false;
  private lastSim = 0;
  private rubber: Rubber | null = null;
  /** Where the rubber last was (sheet px), and the last cell it emptied. */
  private rubbedAt: { x: number; y: number } | null = null;
  private rubbedCell: Box | null = null;
  /** Areas rubbed out since the last frame. */
  private rubbedBoxes: Box[] = [];
  /** The pointer over the sheet while the rubber is in the hand, CSS px. */
  private rubberAt: { x: number; y: number } | null = null;
  /** The copybook is being placed: the pen moves it instead of writing. */
  private placing = false;
  /** The pointers holding the copybook, where each last was, and what the first one took hold of. */
  private holds = new Map<number, { x: number; y: number }>();
  private grip: Grip = 'move';
  /** How far it has been turned by hand, before settling on a quarter turn. */
  private rawTurn = 0;
  /** 特效：雪, while it snows on the sheet. */
  private snow: SnowLayer | null = null;
  private sinceWet = 0;
  /**
   * While it snows the sheet is drawn again every frame, though all that moves is the snow. So
   * the sheet as it is without its snow is kept here, in screen pixels, and only the parts of it
   * that changed are drawn again: a frame of falling snow is this picture and the snow over it.
   */
  private kept: { target: Target; key: string } | null = null;
  /** What changed on the sheet since the kept picture was drawn (device px); null for all of it. */
  private stale: IRect[] | null = null;
  /** Where flakes fall (device px), and whether any were drawn there last frame. */
  private flakeBox: IRect | null = null;
  private flakesDrawn = false;
  /** How much of the lying snow the kept picture shows. */
  private keptShown = -1;
  /**
   * Glass lying over the desk (device px), set by whoever lays it. Whatever changes under a glass
   * has all of it drawn again, so flakes, which move every frame, keep clear of the large ones.
   */
  avoid: IRect[] = [];

  constructor(
    gl: GL,
    brush: BrushState,
    private events: PaperEvents = {},
  ) {
    this.renderer = new PaperRenderer(gl);
    this.renderer.fineBudget = 8_000_000;
    this.engine = new StrokeEngine(brush);
  }

  dispose() {
    this.disposed = true;
    this.snow?.dispose();
    this.snow = null;
    this.kept?.target.dispose();
    this.kept = null;
    this.renderer.dispose();
  }

  // MARK: Sheet configuration

  /** `recording` is how the ink being loaded was written, if it was recorded. */
  layOut(widthCM: number, heightCM: number, ink?: Uint16Array | null, fine?: ArrayBuffer | null, recording?: InkRecording | null) {
    // No longer than the largest texture this device makes, as the rebuilt ink is (see rebuild.ts).
    const maxSide = (this.renderer.gl.getParameter(this.renderer.gl.MAX_TEXTURE_SIZE) as number) || 4096;
    const size = simulationSize(widthCM, heightCM, WEB_SIM_PIXELS, maxSide);
    // Ink kept at another size (a device with larger textures wrote it) cannot be laid on this
    // one: the sheet opens blank, with nothing recorded, rather than half loaded.
    if (ink && ink.length !== size.width * size.height * 4) {
      ink = null;
      fine = null;
      recording = null;
    }
    // At life size a centimetre is this many device pixels (CSS has 96 px to the inch).
    const screenPxPerCM = (96 / 2.54) * this.dpr;
    this.renderer.resize(size.width, size.height, screenPxPerCM / size.pxPerCM);
    this.renderer.pxPerCM = size.pxPerCM;
    if (ink) this.renderer.loadInk(ink);
    if (fine) this.renderer.loadFine(fine);
    this.recorder.reset(size.width, size.height, recording ?? null, !ink);
    this.engine.pxPerCM = size.pxPerCM;
    this.zoom = 1;
    this.pan = { x: 0, y: 0 };
    this.snow?.layOut(size.width, size.height, this.snowSettled);
    this.snowSettled = 0;
    this.sheetCM = { w: widthCM, h: heightCM };
    this.drawDecor();
    this.changed();
  }

  // MARK: 装饰

  private decor: Decor | null = null;
  private sheetCM: { w: number; h: number } | null = null;
  /** Counts the pictures asked for, so one that comes in late is not shown over a newer one. */
  private decorAsked = 0;

  /** The decoration printed on the sheet, under the ink; null for none. */
  setDecor(decor: Decor | null | undefined) {
    if (JSON.stringify(decor ?? null) === JSON.stringify(this.decor)) return;
    this.decor = decor ? { ...decor } : null;
    this.drawDecor();
  }

  /** Draws the decoration again for the sheet as it is laid (its size, its cells). */
  private drawDecor() {
    const asked = ++this.decorAsked;
    const cm = this.sheetCM;
    if (!this.decor || !cm) {
      if (this.renderer.width > 0) this.renderer.setDecorImage(null);
      return;
    }
    const side = Math.min(4096, Math.max(this.renderer.fineWidth, this.renderer.fineHeight, 1024));
    void decorPicture(this.decor, cm.w, cm.h, this.renderer.guide, side)
      .then((picture) => {
        if (this.disposed || asked !== this.decorAsked) return picture?.close();
        this.renderer.setDecorImage(picture);
        picture?.close();
        this.changed();
      })
      .catch((e) => console.warn('Decoration not drawn', e));
  }

  // MARK: 特效：雪

  /** How full the drifts start on the sheet laid out next. */
  private snowSettled = 0;

  /**
   * Snow falls on the sheet and settles on the strokes; `size` 0…1 is how big the flakes are and
   * how deep it can lie, null stops it. `settled` 0…1 is how full the drifts start, on a sheet
   * that had been snowed on before. Set before the sheet is laid out.
   */
  setSnow(size: number | null, settled = 0) {
    this.snow?.dispose();
    this.snow = null;
    this.kept?.target.dispose();
    this.kept = null;
    this.stale = null;
    this.keptShown = -1;
    this.snowSettled = 0;
    if (size !== null) {
      this.snow = new SnowLayer(this.renderer.gl, this.renderer, size);
      if (this.renderer.width > 0) this.snow.layOut(this.renderer.width, this.renderer.height, settled);
      else this.snowSettled = settled;
    }
    this.wake(true);
  }

  /** It snows on the sheet (and not while a recording plays on it). */
  private get snowing() {
    return this.snow && !this.player ? this.snow : null;
  }

  get hasSnow() {
    return !!this.snow;
  }

  /** How full the drifts on the sheet are, 0…1; null when it does not snow. */
  get snowFill(): number | null {
    return this.snow ? this.snow.fill : null;
  }

  /** The sheet as the gallery shows it: with its snow, if it snows. */
  thumbnail(): Promise<Blob | null> {
    return this.picture(900, true, 'image/jpeg');
  }

  /** The sheet as it is on the desk, for a picture of it that is thrown away: synchronous. */
  snapshot(maxSide: number) {
    const snow = this.snowing;
    return this.renderer.image(maxSide, true, false, true, snow ? (w, h) => snow.drawStill(w, h) : undefined);
  }

  /** `area` is what the sheet can be moved about in, `rest` the part of it where it lies at rest. */
  setArea(area: Rect, rest = area) {
    const same = (a: Rect, b: Rect) => a.x === b.x && a.y === b.y && a.w === b.w && a.h === b.h;
    if (same(area, this.area) && same(rest, this.rest)) return;
    this.area = area;
    this.rest = rest;
    this.clampPan();
    this.changed();
  }

  setPaper(paper: PaperKind) {
    if (this.renderer.paper.id === paper.id) return;
    this.renderer.paper = paper;
    this.engine.paper = paper;
    this.renderer.regeneratePaper();
    this.changed();
  }

  setGuide(guide: GuideConfig) {
    if (JSON.stringify(guide) === JSON.stringify(this.renderer.guide)) return;
    this.renderer.guide = { ...guide };
    if (this.decor) this.drawDecor();
    this.changed();
  }

  // MARK: Copybook

  get copybook() {
    return this.renderer.copybook;
  }

  setCopybook(c: Copybook | null) {
    if (JSON.stringify(c) === JSON.stringify(this.renderer.copybook)) return;
    this.renderer.copybook = c ? { ...c } : null;
    if (!c) this.placing = false;
    this.changed();
  }

  /** The copybook's picture, premultiplied; null takes it off the sheet. */
  setCopybookImage(source: TexImageSource | null) {
    this.renderer.setCopybookImage(source);
    this.changed();
  }

  /** While true the pen (finger, mouse) moves the copybook about instead of writing. */
  get placingCopybook() {
    return this.placing && !!this.renderer.copybook && this.renderer.hasCopybookImage;
  }

  setPlacingCopybook(on: boolean) {
    if (on === this.placing) return;
    this.placing = on;
    this.holds.clear();
    if (on) {
      if (this.drawingPointer !== null) this.cancelStroke();
      this.renderer.hover = [0, 0, 0, 0];
      this.rubberAt = null;
    }
    this.changed();
  }

  get copybookFrame(): CopybookFrame | null {
    const c = this.renderer.copybook;
    if (!c || this.renderer.width === 0) return null;
    const sr = this.sheetRect;
    const cx = sr.x + c.cx * sr.w, cy = sr.y + c.cy * sr.h;
    const w = c.width * sr.w, h = w * c.aspect;
    const cos = Math.cos(c.rotation), sin = Math.sin(c.rotation);
    const at = (x: number, y: number) => ({ x: cx + x * cos - y * sin, y: cy + x * sin + y * cos });
    return { cx, cy, w, h, rotation: c.rotation, corners: [at(-w / 2, -h / 2), at(w / 2, -h / 2), at(w / 2, h / 2), at(-w / 2, h / 2)], knob: at(0, -h / 2 - KNOB_OFF) };
  }

  /** What a press at `p` would take hold of. */
  copybookGrip(p: { x: number; y: number }, touch = false): Grip {
    const f = this.copybookFrame;
    if (!f) return 'move';
    const reach = touch ? 30 : 16;
    if (Math.hypot(p.x - f.knob.x, p.y - f.knob.y) <= reach) return 'turn';
    if (f.corners.some((c) => Math.hypot(p.x - c.x, p.y - c.y) <= reach)) return 'size';
    return 'move';
  }

  private placeDown(p: PEvent) {
    const c = this.renderer.copybook;
    if (!c) return;
    if (this.holds.size === 0) {
      this.grip = this.copybookGrip(p, p.e.pointerType === 'touch');
      this.rawTurn = c.rotation;
    }
    if (this.holds.size < 2) this.holds.set(p.e.pointerId, { x: p.x, y: p.y });
  }

  private placeMove(p: PEvent) {
    const prev = this.holds.get(p.e.pointerId);
    const c = this.renderer.copybook;
    const f = this.copybookFrame;
    if (!prev || !c || !f) return;
    const sr = this.sheetRect;
    const next = { x: p.x, y: p.y };
    let cx = f.cx, cy = f.cy, width = c.width, rotation = c.rotation;
    if (this.holds.size === 2) {
      // Two fingers: it follows them, growing and turning as they part and turn.
      const other = [...this.holds.entries()].find(([id]) => id !== p.e.pointerId)![1];
      const m0 = { x: (prev.x + other.x) / 2, y: (prev.y + other.y) / 2 }, m1 = { x: (next.x + other.x) / 2, y: (next.y + other.y) / 2 };
      const d0 = Math.hypot(prev.x - other.x, prev.y - other.y), d1 = Math.hypot(next.x - other.x, next.y - other.y);
      const k = d0 > 1 ? d1 / d0 : 1;
      const turn = d0 > 1 && d1 > 1 ? Math.atan2(next.y - other.y, next.x - other.x) - Math.atan2(prev.y - other.y, prev.x - other.x) : 0;
      const cos = Math.cos(turn), sin = Math.sin(turn);
      const rx = (cx - m0.x) * k, ry = (cy - m0.y) * k;
      cx = m1.x + rx * cos - ry * sin;
      cy = m1.y + rx * sin + ry * cos;
      width *= k;
      this.rawTurn += turn;
      rotation = this.rawTurn;
    } else if (this.grip === 'size') {
      const d0 = Math.hypot(prev.x - cx, prev.y - cy);
      if (d0 > 4) width *= Math.hypot(next.x - cx, next.y - cy) / d0;
    } else if (this.grip === 'turn') {
      this.rawTurn += Math.atan2(next.y - cy, next.x - cx) - Math.atan2(prev.y - cy, prev.x - cx);
      rotation = snapTurn(this.rawTurn);
    } else {
      cx += next.x - prev.x;
      cy += next.y - prev.y;
    }
    this.holds.set(p.e.pointerId, next);
    const placed = clampCopybook({ ...c, cx: (cx - sr.x) / sr.w, cy: (cy - sr.y) / sr.h, width, rotation });
    this.renderer.copybook = placed;
    this.events.onCopybook?.(placed);
    this.changed();
  }

  private placeUp(p: PEvent) {
    if (!this.holds.delete(p.e.pointerId)) return;
    // What is left of a pinch goes on as a plain drag.
    this.grip = 'move';
    this.rawTurn = this.renderer.copybook?.rotation ?? 0;
  }

  setEvaporation(v: number) {
    this.renderer.evaporation = v;
  }

  /** null puts the brush back in the hand. */
  setRubber(rubber: Rubber | null) {
    if (JSON.stringify(rubber) === JSON.stringify(this.rubber)) return;
    this.rubber = rubber;
    this.rubberAt = null;
    this.renderer.hover = [0, 0, 0, 0];
    this.wake(false);
  }

  /** The rubber's outline under the pointer, CSS px, for the desk to draw over the sheet. */
  get rubberOutline(): { rect: Rect; round: boolean } | null {
    const rb = this.rubber, at = this.rubberAt, r = this.renderer;
    if (!rb || !at || r.width === 0) return null;
    const sr = this.sheetRect;
    const k = sr.w / r.width;
    if (rb.kind === 'free') {
      const radius = (rb.diameterCM / 2) * this.engine.pxPerCM * k;
      return { rect: { x: at.x - radius, y: at.y - radius, w: radius * 2, h: radius * 2 }, round: true };
    }
    const [px, py] = this.sheetPoint(at);
    const cell = r.guideCell({ x: px, y: py });
    if (!cell) return null;
    return { rect: { x: sr.x + cell.x0 * k, y: sr.y + cell.y0 * k, w: (cell.x1 - cell.x0) * k, h: (cell.y1 - cell.y0) * k }, round: false };
  }

  private openEraserStep(radius: number, time: number) {
    if (this.eraserOpened) return;
    this.eraserOpened = true;
    this.strokeHasSnapshot = true;
    this.renderer.beginUndoStep(false, this.recorder.beginErase(radius, time));
  }

  private rub(e: PointerEvent) {
    const rb = this.rubber, r = this.renderer;
    if (!rb) return;
    const [x, y] = this.sheetPoint({ x: e.clientX, y: e.clientY });
    const p = { x, y };
    const time = e.timeStamp / 1000;
    if (rb.kind === 'free') {
      if (this.rubbedAt && Math.hypot(p.x - this.rubbedAt.x, p.y - this.rubbedAt.y) < 0.5) return;
      const radius = (rb.diameterCM / 2) * this.engine.pxPerCM;
      this.openEraserStep(radius, time);
      const box = r.erase(this.rubbedAt ?? p, p, radius);
      if (box) this.rubbedBoxes.push(box);
      this.recorder.erasedAt(p, time);
      this.rubbedAt = p;
    } else {
      const cell = r.guideCell(p);
      if (!cell) return;
      const last = this.rubbedCell;
      if (last && last.x0 === cell.x0 && last.y0 === cell.y0) return;
      this.openEraserStep(0, time);
      this.rubbedCell = cell;
      const box = r.eraseBox(cell);
      if (box) this.rubbedBoxes.push(box);
      this.recorder.erasedCell(cell, time);
    }
  }

  get canUndo() {
    return this.renderer.canUndo;
  }
  get canRedo() {
    return this.renderer.canRedo;
  }
  get zoomed() {
    return Math.abs(this.zoom - 1) > 0.01 || this.pan.x !== 0 || this.pan.y !== 0;
  }
  get ready() {
    return this.renderer.width > 0;
  }
  /** The pen (or the rubber) is on the sheet. */
  get writing() {
    return this.drawingPointer !== null || this.engine.isActive;
  }

  /** The writing on the sheet can be played back from a blank sheet. */
  get canReplay() {
    return !this.player && this.recorder.isReplayable;
  }

  undo() {
    if (this.player || this.drawingPointer !== null || !this.renderer.canUndo) return;
    const tag = this.renderer.undo(now());
    if (tag !== null) this.recorder.undid(tag);
    this.snow?.inkChanged();
    this.changed();
  }

  redo() {
    if (this.player || this.drawingPointer !== null || !this.renderer.canRedo) return;
    const tag = this.renderer.redo(now());
    if (tag !== null) this.recorder.redid(tag);
    this.snow?.inkChanged();
    this.changed();
  }

  clearSheet() {
    if (this.player) return;
    if (this.drawingPointer !== null) this.cancelStroke();
    this.renderer.beginUndoStep(true, this.recorder.clear());
    this.renderer.clear();
    this.snow?.inkChanged();
    this.changed();
  }

  resetZoom() {
    this.zoom = 1;
    this.pan = { x: 0, y: 0 };
    this.changed();
  }

  runDemo() {
    const r = this.renderer;
    if (r.width === 0) return;
    r.clear();
    // The reference strokes are not recorded, so what is on the sheet cannot be played back.
    this.recorder.reset(r.width, r.height, null, false);
    this.demo = new DemoPlayer(DEMO_SUITE, [r.width, r.height], () => {
      r.beginUndoStep();
      r.beginStroke();
    }, () => this.events.onStrokeEnd?.());
    this.wake(false);
  }

  /** Settled ink layers, how they were written, and a thumbnail, for saving. */
  async export(): Promise<SheetExport | null> {
    const r = this.renderer;
    // All of it is taken now, as the sheet is at this moment; the pixels arrive later without
    // holding the page up, and the pen may go on writing meanwhile.
    const ink = r.inkData();
    if (!ink) return null;
    const fine = r.fineData();
    const recording = this.recorder.recording;
    const thumbnail = this.thumbnail();
    const { width, height } = r;
    return { ink: await ink, fine: await fine, recording, width, height, thumbnail: await thumbnail };
  }

  // MARK: Playback

  /** Turns the sheet into a player: the pen no longer writes, fingers and the wheel still zoom. */
  play(recording: InkRecording) {
    const r = this.renderer;
    if (r.width === 0) return;
    this.engine.cancel();
    r.clear();
    this.player = new InkPlayer(recording, r.width / Math.max(1, recording.width));
    this.playbackPaused = false;
    this.playSimClock = 0;
    this.changed();
  }

  restart() {
    const recording = this.player?.recording;
    if (recording) this.play(recording);
  }

  setPaused(paused: boolean) {
    if (this.playbackPaused === paused) return;
    this.playbackPaused = paused;
    if (!paused) {
      this.lastFrame = 0;
      this.lastSim = 0;
      this.wake(false);
    } else {
      this.events.onHistory?.();
    }
  }

  /** Seconds played, and in all. */
  get playhead() {
    return this.player?.clock ?? 0;
  }
  get playLength() {
    return this.player?.duration ?? 0;
  }
  /**
   * How the brush lies on the paper while it writes (see StrokeEngine.pose), in the page, CSS
   * px. Null while it is off the paper.
   */
  get brushPose(): { press: number; root: { x: number; y: number }; tip: { x: number; y: number }; width: number } | null {
    const pose = this.rubber || this.player || this.placingCopybook ? null : this.engine.pose;
    const r = this.renderer;
    if (!pose || r.width === 0) return null;
    const sr = this.sheetRect;
    const k = sr.w / r.width;
    const page = (p: [number, number]) => ({ x: sr.x + p[0] * k, y: sr.y + p[1] * k });
    return { press: pose.press, root: page(pose.root), tip: page(pose.tip), width: pose.width * k };
  }

  /** How many CSS px a centimetre of the sheet takes on screen, as it lies now. */
  get screenPxPerCM() {
    const r = this.renderer;
    return r.width === 0 ? 0 : (this.engine.pxPerCM * this.sheetRect.w) / r.width;
  }

  /** The sheet is showing a recording rather than taking the pen. */
  get replaying() {
    return !!this.player;
  }
  get isPlaying() {
    const p = this.player;
    return !!p && !this.playbackPaused && p.clock < p.duration;
  }

  /** The sheet as a picture, at most `maxSide` on its long side. `effects` lays whatever lies on
   *  the strokes (snow) over it, as it lies now. */
  async picture(maxSide = 6000, guides = true, type = 'image/png', paper = true, copybook = true, effects = true): Promise<Blob | null> {
    const snow = effects ? this.snowing : null;
    const img = await this.renderer.imageLater(maxSide, guides, !paper, copybook, snow ? (w, h) => snow.drawStill(w, h) : undefined);
    if (!img) return null;
    const c = document.createElement('canvas');
    c.width = img.width;
    c.height = img.height;
    c.getContext('2d')!.putImageData(img, 0, 0);
    return new Promise((resolve) => c.toBlob(resolve, type, 0.85));
  }

  /** Something other than the ink changed the picture: redraw the whole sheet. */
  private changed() {
    this.events.onHistory?.();
    this.wake(true);
  }

  // MARK: View transform

  /** The sheet on the page, CSS px. */
  get sheetRect(): Rect {
    const r = this.renderer;
    const a = this.rest;
    if (r.width === 0) return { x: a.x + a.w / 2, y: a.y + a.h / 2, w: 0, h: 0 };
    const pad = 16;
    const fit = Math.min((a.w - 2 * pad) / r.width, (a.h - 2 * pad) / r.height);
    const w = r.width * fit * this.zoom, h = r.height * fit * this.zoom;
    return { x: a.x + a.w / 2 - w / 2 + this.pan.x, y: a.y + a.h / 2 - h / 2 + this.pan.y, w, h };
  }

  /** Where the sheet would lie at rest for a sheet of this shape, before it is loaded. */
  static restingRect(area: Rect, widthCM: number, heightCM: number): Rect {
    const pad = 16;
    const fit = Math.min((area.w - 2 * pad) / widthCM, (area.h - 2 * pad) / heightCM);
    const w = widthCM * fit, h = heightCM * fit;
    return { x: area.x + area.w / 2 - w / 2, y: area.y + area.h / 2 - h / 2, w, h };
  }

  /** What the sheet draws on, its shadow included. */
  get bounds(): Rect {
    const s = this.sheetRect;
    const pad = s.h * 0.02 + 12;
    return { x: s.x - pad, y: s.y - pad, w: s.w + 2 * pad, h: s.h + 2 * pad };
  }

  private sheetPoint(p: { x: number; y: number }): [number, number] {
    const r = this.sheetRect;
    return [((p.x - r.x) / r.w) * this.renderer.width, ((p.y - r.y) / r.h) * this.renderer.height];
  }

  private clampPan() {
    const r = this.sheetRect;
    const keep = 80;
    const a = this.area;
    this.pan.x += Math.max(a.x + keep - (r.x + r.w), Math.min(0, a.x + a.w - keep - r.x));
    this.pan.y += Math.max(a.y + keep - (r.y + r.h), Math.min(0, a.y + a.h - keep - r.y));
    if (this.zoom <= 1.001) this.pan = { x: 0, y: 0 };
  }

  private zoomAround(point: { x: number; y: number }, factor: number) {
    const before = this.sheetRect;
    const ax = (point.x - before.x) / before.w, ay = (point.y - before.y) / before.h;
    this.zoom = Math.min(6, Math.max(1, this.zoom * factor));
    const after = this.sheetRect;
    // Keep the sheet point under the fingers where it was.
    this.pan.x += point.x - (after.x + ax * after.w);
    this.pan.y += point.y - (after.y + ay * after.h);
    this.clampPan();
  }

  onWheel = (e: WheelEvent) => {
    e.preventDefault();
    if (e.ctrlKey || e.metaKey) {
      // Trackpad pinch arrives as a wheel with ctrl held.
      this.zoomAround({ x: e.clientX, y: e.clientY }, Math.exp(-e.deltaY * 0.01));
    } else {
      this.pan.x -= e.deltaX;
      this.pan.y -= e.deltaY;
      this.clampPan();
    }
    this.changed();
    return true;
  };

  // MARK: Pointers

  private sample(e: PointerEvent): BrushSample {
    const isPencil = e.pointerType === 'pen';
    const tilt = isPencil ? penTilt(e) : { altitude: Math.PI / 2, azimuth: null };
    return {
      position: this.sheetPoint({ x: e.clientX, y: e.clientY }),
      force: isPencil ? e.pressure : 0,
      altitude: tilt.altitude,
      azimuth: tilt.azimuth ?? [0, 0],
      time: e.timeStamp / 1000,
      isPencil,
    };
  }

  private setHover(e: PointerEvent | null) {
    const r = this.renderer;
    // Only a hovering pen casts its shadow on the sheet: a mouse has the drawn brush, which
    // throws its own.
    if (!e || r.width === 0 || e.pointerType !== 'pen') {
      r.hover = [0, 0, 0, 0];
    } else {
      const p = this.sheetPoint({ x: e.clientX, y: e.clientY });
      r.hover = [p[0] / r.width, p[1] / r.height, 0.15, this.drawingPointer === null ? 1 : 0];
    }
    this.wake(false);
  }

  onHover = (p: PEvent | null) => {
    if (this.player || this.placingCopybook) return;
    if (this.rubber) {
      this.rubberAt = p && p.e.pointerType !== 'touch' ? { x: p.x, y: p.y } : this.drawingPointer !== null ? this.rubberAt : null;
      this.events.onWake?.();
      return;
    }
    if (!p) {
      if (this.drawingPointer === null) this.setHover(null);
      return;
    }
    if (p.e.pointerType !== 'touch' && this.drawingPointer === null) this.setHover(p.e);
  };

  onDown = (p: PEvent) => {
    const e = p.e;
    const r = this.renderer;
    if (r.width === 0) return;
    if (e.pointerType === 'touch' && !this.placingCopybook) {
      // Ignore palm contacts while the pen is actively writing on the sheet.
      if (this.drawingPointer !== null && this.pencilSeen) return;
      this.touches.set(e.pointerId, { x: e.clientX, y: e.clientY });
      if (this.touches.size === 2) {
        // A second finger: this is a pinch, not a stroke.
        if (this.drawingPointer !== null && !this.pencilSeen) this.cancelStroke();
        this.pinch = this.pinchState();
        return;
      }
      if (this.touches.size > 2 || this.pencilSeen) return;
    }
    if (e.pointerType === 'mouse' && e.button !== 0) {
      // Middle or right drag slides the sheet about.
      this.touches.set(e.pointerId, { x: e.clientX, y: e.clientY });
      return;
    }
    if (this.player) return;
    if (this.placingCopybook) {
      this.placeDown(p);
      return;
    }
    if (e.pointerType === 'pen') {
      if (this.drawingPointer !== null && !this.pencilSeen) this.cancelStroke();
      this.pencilSeen = true;
      this.touches.clear();
      this.pinch = null;
    }
    if (this.drawingPointer !== null) return;
    this.drawingPointer = e.pointerId;
    r.hover[3] = 0;
    if (this.rubber) {
      // One drag of the rubber is one undo step, opened lazily once something is rubbed.
      this.strokeHasSnapshot = false;
      this.eraserOpened = false;
      this.rubbedAt = null;
      this.rubbedCell = null;
      this.rub(e);
      this.rubberAt = { x: p.x, y: p.y };
      this.wake(false);
      return;
    }
    this.strokeSavedLoad = this.engine.brush.load;
    // A dry brush leaves no mark, so there is nothing to undo.
    this.strokeHasSnapshot = this.engine.brush.load > 0.003;
    if (!this.strokeHasSnapshot) this.events.onDry?.();
    const first = this.sample(e);
    const seed = Math.random();
    if (this.strokeHasSnapshot) r.beginUndoStep(false, this.recorder.beginStroke(this.engine.brush, this.engine.paper, r.evaporation, seed, first));
    r.beginStroke();
    this.engine.begin(first, seed);
    this.wake(false);
  };

  private pinchState() {
    const [a, b] = [...this.touches.values()];
    return { dist: Math.hypot(a.x - b.x, a.y - b.y), mid: { x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 } };
  }

  onMove = (p: PEvent) => {
    const e = p.e;
    if (this.holds.has(e.pointerId)) {
      this.placeMove(p);
      return;
    }
    if (this.touches.has(e.pointerId)) {
      const prev = this.touches.get(e.pointerId)!;
      const q = { x: e.clientX, y: e.clientY };
      this.touches.set(e.pointerId, q);
      if (this.pinch && this.touches.size === 2) {
        const next = this.pinchState();
        this.pan.x += next.mid.x - this.pinch.mid.x;
        this.pan.y += next.mid.y - this.pinch.mid.y;
        this.zoomAround(next.mid, next.dist / Math.max(1, this.pinch.dist));
        this.pinch = next;
        this.changed();
        return;
      }
      if (e.pointerType === 'mouse') {
        this.pan.x += q.x - prev.x;
        this.pan.y += q.y - prev.y;
        this.clampPan();
        this.changed();
        return;
      }
    }
    if (this.drawingPointer === e.pointerId) {
      const events = e.getCoalescedEvents?.() ?? [];
      if (this.rubber) {
        for (const c of events.length ? events : [e]) this.rub(c);
        this.rubberAt = { x: p.x, y: p.y };
      } else {
        for (const c of events.length ? events : [e]) {
          const s = this.sample(c);
          this.engine.move(s);
          if (this.strokeHasSnapshot) this.recorder.add(s);
        }
        // Ran dry partway through and still writing.
        if (this.engine.brush.load <= 0.003) this.events.onDry?.();
      }
      this.wake(false);
    }
  };

  onUp = (p: PEvent) => {
    const e = p.e;
    this.placeUp(p);
    if (this.touches.delete(e.pointerId)) {
      if (this.touches.size === 2) {
        this.pinch = this.pinchState();
      } else if (this.touches.size < 2 && this.pinch) {
        this.pinch = null;
        this.clampPan();
        this.changed();
      }
    }
    if (this.drawingPointer !== e.pointerId) return;
    if (this.rubber) this.rub(e);
    else {
      const last = this.sample(e);
      this.engine.move(last);
      if (this.strokeHasSnapshot) this.recorder.add(last);
    }
    this.finishStroke(e);
  };

  /** The stroke, or the drag of the rubber, is over and what it left on the sheet stays. */
  private finishStroke(e: PointerEvent) {
    if (this.rubber) {
      if (this.eraserOpened) this.recorder.finish();
      this.eraserOpened = false;
      this.drawingPointer = null;
      // A finger takes the outline away with it; a hovering mouse or pen keeps it.
      if (e.pointerType === 'touch') this.rubberAt = null;
      this.events.onHistory?.();
      if (this.strokeHasSnapshot) this.events.onStrokeEnd?.();
      this.wake(false);
      return;
    }
    this.engine.end();
    if (this.strokeHasSnapshot) this.recorder.finish();
    this.drawingPointer = null;
    this.events.onHistory?.();
    if (this.strokeHasSnapshot) this.events.onStrokeEnd?.();
    if (e.pointerType !== 'touch') this.setHover(e);
    this.wake(false);
  }

  onCancel = (p: PEvent) => {
    const e = p.e;
    this.placeUp(p);
    if (this.touches.delete(e.pointerId)) {
      if (this.touches.size === 2) this.pinch = this.pinchState();
      else if (this.touches.size < 2) this.pinch = null;
    }
    // Broken off (the up never came, the window was left): the hand wrote what is there, so it
    // stays. Where the event says the pointer is may be nowhere, so it adds nothing more.
    if (this.drawingPointer === e.pointerId) {
      this.finishStroke(e);
      this.setHover(null);
    }
  };

  /** Takes the stroke back: a second finger arrived, so it was the start of a pinch. */
  private cancelStroke() {
    if (!this.rubber) {
      this.engine.cancel();
      this.engine.brush.load = this.strokeSavedLoad;
    }
    if (this.strokeHasSnapshot) {
      this.recorder.abandon();
      this.renderer.abandonStep(now());
    }
    this.eraserOpened = false;
    this.strokeHasSnapshot = false;
    this.rubberAt = null;
    this.drawingPointer = null;
    this.snow?.inkChanged();
    this.changed();
  }

  // MARK: Frames

  /** `full` when anything but the brush changed the picture. */
  wake(full = true) {
    if (full) this.needsFull = true;
    this.lastActivity = now();
    this.lastInput = this.lastActivity;
    this.events.onWake?.();
  }

  /** True while ink is moving or wet, or input just arrived. */
  get active() {
    const t = now();
    const frozenPlayback = !!this.player && this.playbackPaused;
    const liveInk = !frozenPlayback && (this.engine.isActive || this.renderer.isWet);
    return (
      !this.disposed &&
      (!!this.snowing?.isLive ||
        liveInk ||
        !!this.demo ||
        this.isPlaying ||
        t - this.lastActivity <= 0.4 ||
        t - this.lastInput < 0.3 ||
        this.needsFull)
    );
  }

  /**
   * Moves the ink on by a frame. Returns the parts of the screen (device px) that changed, or
   * `full` for the whole sheet.
   */
  step(): { full: boolean; rects: IRect[] } {
    const r = this.renderer;
    const t = now();
    const dt = this.lastFrame > 0 ? Math.min(0.1, t - this.lastFrame) : 1 / 60;
    this.lastFrame = t;
    if (r.width === 0 || this.disposed) return { full: false, rects: [] };

    if (this.demo) {
      this.demo.advance(this.engine, t);
      this.lastActivity = t;
      if (this.demo.isFinished) {
        this.demo = null;
        this.events.onHistory?.();
      }
    }

    const player = this.player;
    const frozenPlayback = !!player && this.playbackPaused;
    let stampBounds: Box | null = null;
    const mergeStampBounds = (min: [number, number], max: [number, number]) => {
      const b: Box = { x0: min[0] - 24, y0: min[1] - 24, x1: max[0] + 24, y1: max[1] + 24 };
      if (!stampBounds) stampBounds = b;
      else {
        stampBounds.x0 = Math.min(stampBounds.x0, b.x0);
        stampBounds.y0 = Math.min(stampBounds.y0, b.y0);
        stampBounds.x1 = Math.max(stampBounds.x1, b.x1);
        stampBounds.y1 = Math.max(stampBounds.y1, b.y1);
      }
    };
    const retiredBoxes: Box[] = [];

    if (player) {
      if (frozenPlayback) {
        this.lastSim = t;
      } else {
        const playerRunning = player.clock < player.duration;
        const totalSim = dt * this.playbackSpeed;
        if (totalSim > 0 && (playerRunning || r.isWet)) {
          // Slice playback time strictly below `PaperRenderer` cap (8/240s) so `8×` replay
          // preserves 100% of capillary diffusion time and interleaves stamps with simulation.
          const maxSlice = 7 / 240;
          const slices = Math.max(1, Math.ceil(totalSim / maxSlice));
          const sliceDt = totalSim / slices;
          for (let s = 0; s < slices; s++) {
            this.playSimClock += sliceDt;
            if (player.clock < player.duration) {
              const res = player.advance(sliceDt, this.engine, r, this.playSimClock);
              this.rubbedBoxes.push(...res.rubbed);
              if (res.cleared) this.needsFull = true;
              this.lastActivity = t;
              this.lastInput = t;
            }
            const pending = this.engine.takeStamps();
            if (pending.contact.count > 0 || pending.seep.count > 0) mergeStampBounds(pending.min, pending.max);
            r.applyStamps(pending.contact, pending.seep, pending.min, pending.max, this.playSimClock);
            r.simulate(sliceDt, this.playSimClock);
            retiredBoxes.push(...r.retiredRects);
          }
        }
        this.lastSim = t;
      }
    } else {
      if (this.engine.isActive) this.engine.tick(dt, t);
      const pending = this.engine.takeStamps();
      if (pending.contact.count > 0 || pending.seep.count > 0) mergeStampBounds(pending.min, pending.max);
      r.applyStamps(pending.contact, pending.seep, pending.min, pending.max, t);
      // Ink only drying wants no more than 30 steps of the simulation a second.
      const busy = this.engine.isActive || !!this.demo || pending.contact.count > 0 || t - this.lastInput < 0.3;
      if (busy || t - this.lastSim >= 1 / 31) {
        const rawDt = this.lastSim > 0 ? Math.min(0.1, t - this.lastSim) : dt;
        r.simulate(rawDt, t);
        retiredBoxes.push(...r.retiredRects);
        this.lastSim = t;
      }
    }

    let full = this.needsFull;
    this.needsFull = false;
    const boxes: Box[] = [];
    const snow = this.snowing;
    if (snow) {
      // Where the ink changed, the snow looks again at what it lies on. Wet ink creeps, so its
      // tiles are looked at now and then too.
      if (stampBounds) snow.inkChanged(stampBounds);
      for (const b of this.rubbedBoxes) snow.inkChanged(b);
      for (const b of retiredBoxes) snow.inkChanged(b);
      if (t - this.sinceWet > 0.33) {
        this.sinceWet = t;
        for (const b of r.wetRects) snow.inkChanged(b);
      }
      // Flakes fall over the sheet alone, as much of it as shows: over the desk too they would
      // have all of the screen, and every glass on it, drawn again each frame. For the same reason
      // they stop short of a large glass lying over the sheet, as if they fell behind it.
      const sr = this.sheetRect, a = this.area, d = this.dpr;
      const box: IRect = {
        x0: Math.ceil(Math.max(sr.x, a.x) * d),
        y0: Math.ceil(Math.max(sr.y, a.y) * d),
        x1: Math.floor(Math.min(sr.x + sr.w, a.x + a.w) * d),
        y1: Math.floor(Math.min(sr.y + sr.h, a.y + a.h) * d),
      };
      const size = (q: IRect) => Math.max(0, q.x1 - q.x0) * Math.max(0, q.y1 - q.y0);
      const whole = size(box);
      for (const g of this.avoid) {
        // Small ones (a button) cost little to draw again; one in the middle of the sheet would
        // take too much of the snow with it.
        if (size(g) < whole / 40) continue;
        if (g.x1 <= box.x0 || g.x0 >= box.x1 || g.y1 <= box.y0 || g.y0 >= box.y1) continue;
        const cuts: IRect[] = [
          { ...box, y1: g.y0 },
          { ...box, y0: g.y1 },
          { ...box, x1: g.x0 },
          { ...box, x0: g.x1 },
        ];
        const best = cuts.reduce((m, c) => (size(c) > size(m) ? c : m));
        if (size(best) >= size(box) * 0.6) Object.assign(box, best);
      }
      this.flakeBox = size(box) > 0 ? box : null;
      const kx = r.width / Math.max(sr.w * d, 1e-6), ky = r.height / Math.max(sr.h * d, 1e-6);
      snow.advance(dt, t, {
        x0: (box.x0 - sr.x * d) * kx,
        y0: (box.y0 - sr.y * d) * ky,
        x1: (box.x1 - sr.x * d) * kx,
        y1: (box.y1 - sr.y * d) * ky,
      }, {
        // The whole view, for the flakes out of focus: they belong to the lens, not the sheet.
        x0: (a.x - sr.x) * d * kx,
        y0: (a.y - sr.y) * d * ky,
        x1: (a.x + a.w - sr.x) * d * kx,
        y1: (a.y + a.h - sr.y) * d * ky,
      });
      this.lastActivity = t;
      // Snow that settled, slid or was knocked off: the sheet's picture changes there.
      boxes.push(...snow.takeChanged());
      // And it comes over a moment, all of it at once.
      if (snow.shown !== this.keptShown) full = true;
    }

    if (!full) {
      // Between full redraws only the places that changed are shaded: under the brush, where
      // ink is still wet, and under the shadow of the hovering tip.
      if (stampBounds) boxes.push(stampBounds);
      boxes.push(...retiredBoxes, ...this.rubbedBoxes);
      // Drying is slow to the eye: 20 times a second is plenty; skip when playback is paused.
      if (!frozenPlayback && t - this.lastDamp > 0.05) {
        this.lastDamp = t;
        boxes.push(...r.wetRects);
      }
      const h = r.hover;
      if (h.some((v, i) => v !== this.drawnHover[i])) {
        for (const x of [this.drawnHover, h]) {
          if (x[3] <= 0) continue;
          const cx = x[0] * r.width, cy = x[1] * r.height;
          const reach = 0.15 * r.height + 4;
          boxes.push({ x0: cx - reach, y0: cy - reach, x1: cx + reach, y1: cy + reach });
        }
      }
    }
    this.rubbedBoxes = [];
    this.drawnHover = [...r.hover] as [number, number, number, number];
    if (!frozenPlayback && (this.engine.isActive || r.isWet)) this.lastActivity = t;

    const d = this.dpr;
    const sr = this.sheetRect;
    const sx = (sr.w * d) / r.width, sy = (sr.h * d) / r.height;
    const rects: IRect[] = [];
    for (const b of boxes) {
      const x0 = Math.floor(sr.x * d + b.x0 * sx) - 2, y0 = Math.floor(sr.y * d + b.y0 * sy) - 2;
      const x1 = Math.ceil(sr.x * d + b.x1 * sx) + 2, y1 = Math.ceil(sr.y * d + b.y1 * sy) + 2;
      if (x1 > x0 && y1 > y0) rects.push({ x0, y0, x1, y1 });
    }
    if (snow) {
      // The kept picture of the sheet, and the snow lying on it, is brought up to date where
      // either changed. All that is drawn anew each frame is what is in the air.
      if (full || !this.stale || this.stale.length + rects.length > 48) this.stale = null;
      else this.stale.push(...rects);
      const falling = snow.falling;
      if ((falling || this.flakesDrawn) && this.flakeBox) rects.push(this.flakeBox);
      this.flakesDrawn = falling;
    }
    return { full, rects };
  }

  draw(scissor: IRect, viewW: number, viewH: number, dpr: number) {
    const r = this.renderer;
    if (r.width === 0) return;
    const sr = this.sheetRect;
    const gl = r.gl;
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    const rect: [number, number, number, number] = [sr.x * dpr, sr.y * dpr, sr.w * dpr, sr.h * dpr];
    const snow = this.snowing;
    if (!snow) {
      r.composite(rect, viewW, viewH, true, true, [scissor]);
      return;
    }
    // The sheet from its kept picture: as much of the sheet and its shadow as is on screen.
    const b = this.bounds;
    const ox = Math.max(0, Math.floor(b.x * dpr)), oy = Math.max(0, Math.floor(b.y * dpr));
    const cw = Math.min(viewW, Math.ceil((b.x + b.w) * dpr)) - ox, ch = Math.min(viewH, Math.ceil((b.y + b.h) * dpr)) - oy;
    if (cw <= 0 || ch <= 0) return;
    const key = `${rect.join(',')}|${ox},${oy},${cw},${ch}`;
    if (!this.kept || this.kept.target.width !== cw || this.kept.target.height !== ch) {
      this.kept?.target.dispose();
      this.kept = { target: new Target(gl, cw, ch, formats(gl).rgba8), key: '' };
    }
    const kept = this.kept;
    // Slid, zoomed or laid somewhere else: all of it is drawn again.
    if (kept.key !== key) this.stale = null;
    kept.key = key;
    const boxes: IRect[] = [];
    if (!this.stale) boxes.push({ x0: 0, y0: 0, x1: cw, y1: ch });
    else {
      for (const s of this.stale) {
        const x0 = Math.max(0, s.x0 - ox), y0 = Math.max(0, s.y0 - oy), x1 = Math.min(cw, s.x1 - ox), y1 = Math.min(ch, s.y1 - oy);
        if (x1 > x0 && y1 > y0) boxes.push({ x0, y0, x1, y1 });
      }
    }
    this.stale = [];
    this.keptShown = snow.shown;
    if (boxes.length) {
      gl.bindFramebuffer(gl.FRAMEBUFFER, kept.target.fbo);
      gl.viewport(0, 0, cw, ch);
      gl.enable(gl.SCISSOR_TEST);
      gl.clearColor(0, 0, 0, 0);
      for (const q of boxes) {
        gl.scissor(q.x0, ch - q.y1, q.x1 - q.x0, q.y1 - q.y0);
        gl.clear(gl.COLOR_BUFFER_BIT);
      }
      const inKept: [number, number, number, number] = [rect[0] - ox, rect[1] - oy, rect[2], rect[3]];
      r.composite(inKept, cw, ch, true, true, boxes);
      // The snow lying on the strokes, over the sheet alone.
      gl.bindFramebuffer(gl.FRAMEBUFFER, kept.target.fbo);
      for (const q of boxes) {
        const x0 = Math.max(q.x0, Math.floor(inKept[0])), y0 = Math.max(q.y0, Math.floor(inKept[1]));
        const x1 = Math.min(q.x1, Math.ceil(inKept[0] + inKept[2])), y1 = Math.min(q.y1, Math.ceil(inKept[1] + inKept[3]));
        if (x1 <= x0 || y1 <= y0) continue;
        gl.enable(gl.SCISSOR_TEST);
        gl.scissor(x0, ch - y1, x1 - x0, y1 - y0);
        snow.drawLying(inKept, cw, ch, snow.shown);
      }
      gl.bindFramebuffer(gl.FRAMEBUFFER, null);
      gl.viewport(0, 0, viewW, viewH);
    }
    {
      const x0 = Math.max(scissor.x0, ox), y0 = Math.max(scissor.y0, oy), x1 = Math.min(scissor.x1, ox + cw), y1 = Math.min(scissor.y1, oy + ch);
      if (x1 > x0 && y1 > y0) {
        gl.enable(gl.SCISSOR_TEST);
        gl.scissor(x0, viewH - y1, x1 - x0, y1 - y0);
        r.blit(kept.target.tex, ox, viewH - (oy + ch));
      }
    }
    const fb = this.flakeBox;
    if (fb && snow.falling) {
      const x0 = Math.max(scissor.x0, fb.x0), y0 = Math.max(scissor.y0, fb.y0);
      const x1 = Math.min(scissor.x1, fb.x1), y1 = Math.min(scissor.y1, fb.y1);
      if (x1 > x0 && y1 > y0) {
        gl.enable(gl.SCISSOR_TEST);
        gl.scissor(x0, viewH - y1, x1 - x0, y1 - y0);
        snow.drawFalling(rect, viewW, viewH);
      }
    }
  }
}
