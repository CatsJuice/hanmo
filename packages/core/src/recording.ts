// Port of apps/ios/Hanmo/Ink/InkRecording.swift: how a work was written, stroke by stroke, so
// that it can be written again in front of you.
//
// Only what is still on the sheet is kept: steps that were undone are dropped, and everything
// before the last time the sheet was cleared is left out. Each stroke carries the brush as it
// was when it touched the paper (kind, ink load, ink colour, the bristle seed), so playback
// needs nothing of the dipping and scraping that happened between strokes.
//
// On disk it is JSON with the float data base64-encoded, the same shape as the iOS app's
// property list, so the sample works can be carried over as they are.
import type { BrushState } from './brush';
import { findBrush, findPaper, type PaperKind, type Vec2 } from './models';
import type { BrushSample, StampList, StrokeEngine } from './stroke';

export const RECORDING_VERSION = 1;

/** Seconds since 2001, the clock the iOS app stamps ops with. */
export const recordingClock = () => Date.now() / 1000 - 978_307_200;

export interface RecordedStroke {
  /** The brush kind; the iOS app writes the whole kind, only its id is read. */
  brush: { id: string };
  scale: number;
  sensitivity: number;
  stabilizer: number;
  /** Ink on the brush when it touched down. */
  load: number;
  pigment: number[];
  /** Gold in the ink (泥金); left out when there is none. */
  metal?: number;
  paperID: string;
  evaporation: number;
  seed: number;
  isPencil: boolean;
  /** `STROKE_STRIDE` floats a sample: seconds since touch-down, x, y, force, altitude, azimuth x, azimuth y. */
  samples: Float32Array;
}

export interface RecordedErase {
  /** Rubber radius in sheet pixels; 0 when it took out whole guide cells. */
  radius: number;
  /** Round rubber: seconds, x, y. Cells: seconds, x0, y0, x1, y1. */
  points: Float32Array;
}

export interface RecordedOp {
  kind: 'stroke' | 'erase' | 'clear';
  /** When it began, seconds since 2001. */
  at: number;
  stroke?: RecordedStroke;
  erase?: RecordedErase;
}

export interface InkRecording {
  version: number;
  /** Simulation size of the sheet the strokes were written on, in pixels. */
  width: number;
  height: number;
  /** The first op was written on a blank sheet. When false, there was ink before recording
   *  began, so playing back would leave it out. */
  fromBlank: boolean;
  ops: RecordedOp[];
}

export const STROKE_STRIDE = 7;
const eraseStride = (e: RecordedErase) => (e.radius > 0 ? 3 : 5);

function lastTime(data: Float32Array, stride: number) {
  const n = Math.floor(data.length / stride);
  return n > 0 ? data[(n - 1) * stride] : 0;
}

/** Seconds from the first touch to the last. */
export function opDuration(op: RecordedOp) {
  if (op.kind === 'stroke') return op.stroke ? lastTime(op.stroke.samples, STROKE_STRIDE) : 0;
  if (op.kind === 'erase') return op.erase ? lastTime(op.erase.points, eraseStride(op.erase)) : 0;
  return 0;
}

/** There is something to play, and nothing from before the recording is missing. */
export function isReplayable(r: InkRecording | null | undefined) {
  return !!r && r.fromBlank && r.ops.some((o) => o.kind === 'stroke');
}

/**
 * The same recording on a sheet of the same paper simulated at another resolution: positions,
 * rubber sizes and cells scaled to fit. Null if the sheet is not the same shape.
 */
export function scaleRecording(r: InkRecording, width: number, height: number): InkRecording | null {
  if (r.width === width && r.height === height) return r;
  if (r.width <= 0 || r.height <= 0 || width <= 0 || height <= 0 || Math.abs(r.width / r.height - width / height) > 0.015 * (width / height)) return null;
  const kx = width / r.width, ky = height / r.height, kr = (kx + ky) * 0.5;
  const ops = r.ops.map((op): RecordedOp => {
    if (op.stroke) {
      const samples = op.stroke.samples.slice();
      for (let o = 0; o < samples.length; o += STROKE_STRIDE) {
        samples[o + 1] *= kx;
        samples[o + 2] *= ky;
      }
      return { ...op, stroke: { ...op.stroke, samples } };
    }
    if (op.erase) {
      const e = op.erase, stride = eraseStride(e);
      const points = e.points.slice();
      if (e.radius > 0) {
        for (let o = 0; o < points.length; o += stride) {
          points[o + 1] *= kx;
          points[o + 2] *= ky;
        }
      } else {
        for (let o = 0; o < points.length; o += stride) {
          points[o + 1] = Math.round(points[o + 1] * kx);
          points[o + 2] = Math.round(points[o + 2] * ky);
          points[o + 3] = Math.round(points[o + 3] * kx);
          points[o + 4] = Math.round(points[o + 4] * ky);
        }
      }
      return { ...op, erase: { radius: e.radius * kr, points } };
    }
    return op;
  });
  return { ...r, width, height, ops };
}

// MARK: File

function toBase64(a: Float32Array) {
  const bytes = new Uint8Array(a.buffer, a.byteOffset, a.byteLength);
  let s = '';
  for (let i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(s);
}

function fromBase64(s: string) {
  const bin = atob(s);
  const bytes = new Uint8Array(bin.length - (bin.length % 4));
  for (let i = 0; i < bytes.length; i++) bytes[i] = bin.charCodeAt(i);
  return new Float32Array(bytes.buffer);
}

export function encodeRecording(r: InkRecording): string {
  return JSON.stringify(r, (_key, value) => (value instanceof Float32Array ? toBase64(value) : value));
}

export function decodeRecording(json: string): InkRecording | null {
  try {
    const r = JSON.parse(json);
    if (
      typeof r !== 'object' ||
      !r ||
      typeof r.version !== 'number' ||
      r.version < 1 ||
      r.version > RECORDING_VERSION ||
      !Number.isFinite(r.width) ||
      r.width <= 0 ||
      !Number.isFinite(r.height) ||
      r.height <= 0 ||
      !Array.isArray(r.ops)
    ) {
      return null;
    }
    for (const op of r.ops as RecordedOp[]) {
      if (!op || (op.kind !== 'stroke' && op.kind !== 'erase' && op.kind !== 'clear')) return null;
      if (op.stroke) {
        if (typeof (op.stroke.samples as unknown) !== 'string' || !Array.isArray(op.stroke.pigment)) return null;
        op.stroke.samples = fromBase64(op.stroke.samples as unknown as string);
      }
      if (op.erase) {
        if (typeof (op.erase.points as unknown) !== 'string') return null;
        op.erase.points = fromBase64(op.erase.points as unknown as string);
      }
    }
    return { version: r.version, width: r.width, height: r.height, fromBlank: !!r.fromBlank, ops: r.ops };
  } catch {
    return null;
  }
}

// MARK: Recording

/** A guide cell or rubbed area, in sheet pixels. */
export type SheetBox = { x0: number; y0: number; x1: number; y1: number };

/**
 * Writes down what happens on the sheet, in step with the canvas's undo history: every step
 * carries a tag, and undo and redo hand the tag back, so the two never disagree.
 */
export class InkRecorder {
  private width = 0;
  private height = 0;
  private fromBlank = true;
  private ops: { tag: number; op: RecordedOp }[] = [];
  private undone = new Set<number>();
  private nextTag = 1;
  /** The op being written, its tag, and the touch time it began at. */
  private current: { tag: number; op: RecordedOp; start: number } | null = null;
  private values: number[] = [];

  /** Starts over on a sheet of this size. `recording` continues one from storage; `blank` says
   *  whether the sheet is empty, which is what makes a fresh recording complete. */
  reset(width: number, height: number, recording: InkRecording | null, blank: boolean) {
    this.width = width;
    this.height = height;
    this.ops = [];
    this.undone.clear();
    this.current = null;
    this.values = [];
    // A recording made on a sheet simulated finer (on an iPad) carries on at this resolution.
    const scaled = recording && !blank ? scaleRecording(recording, width, height) : null;
    if (scaled) {
      this.fromBlank = scaled.fromBlank;
      for (const op of scaled.ops) this.ops.push({ tag: this.nextTag++, op });
    } else {
      this.fromBlank = blank;
    }
  }

  /** A new step closes off redo, so whatever was undone is gone for good. */
  private startStep() {
    this.current = null;
    this.values = [];
    if (this.undone.size) {
      this.ops = this.ops.filter((o) => !this.undone.has(o.tag));
      this.undone.clear();
    }
    return this.nextTag++;
  }

  /** Opens a stroke and returns the tag for its undo step. */
  beginStroke(brush: BrushState, paper: PaperKind, evaporation: number, seed: number, first: BrushSample) {
    const tag = this.startStep();
    const stroke: RecordedStroke = {
      brush: { id: brush.kind.id },
      scale: brush.scale,
      sensitivity: brush.sensitivity,
      stabilizer: brush.stabilizer,
      load: brush.load,
      pigment: [...brush.pigment],
      ...(brush.metal > 0 ? { metal: brush.metal } : {}),
      paperID: paper.id,
      evaporation,
      seed,
      isPencil: first.isPencil,
      samples: new Float32Array(0),
    };
    this.current = { tag, op: { kind: 'stroke', at: recordingClock(), stroke }, start: first.time };
    this.add(first);
    return tag;
  }

  add(s: BrushSample) {
    const c = this.current;
    if (!c || c.op.kind !== 'stroke') return;
    this.values.push(s.time - c.start, s.position[0], s.position[1], s.force, s.altitude, s.azimuth[0], s.azimuth[1]);
  }

  /** Opens a pass of the rubber; `radius` 0 for whole cells. Returns the tag for its undo step. */
  beginErase(radius: number, time: number) {
    const tag = this.startStep();
    this.current = { tag, op: { kind: 'erase', at: recordingClock(), erase: { radius, points: new Float32Array(0) } }, start: time };
    return tag;
  }

  erasedAt(p: { x: number; y: number }, time: number) {
    const c = this.current;
    if (!c || !c.op.erase || c.op.erase.radius <= 0) return;
    this.values.push(time - c.start, p.x, p.y);
  }

  erasedCell(cell: SheetBox, time: number) {
    const c = this.current;
    if (!c || !c.op.erase || c.op.erase.radius !== 0) return;
    this.values.push(time - c.start, cell.x0, cell.y0, cell.x1, cell.y1);
  }

  /** The stroke or rubbing in progress is done and stays. */
  finish() {
    const c = this.current;
    if (!c) return;
    const data = new Float32Array(this.values);
    if (c.op.stroke) c.op.stroke.samples = data;
    if (c.op.erase) c.op.erase.points = data;
    this.ops.push({ tag: c.tag, op: c.op });
    this.current = null;
    this.values = [];
  }

  /** The stroke in progress was taken back before it was finished. */
  abandon() {
    this.current = null;
    this.values = [];
  }

  /** The sheet was cleared. Returns the tag for its undo step. */
  clear() {
    const tag = this.startStep();
    this.ops.push({ tag, op: { kind: 'clear', at: recordingClock() } });
    return tag;
  }

  undid(tag: number) {
    this.undone.add(tag);
  }

  redid(tag: number) {
    this.undone.delete(tag);
  }

  /** What is on the sheet now, from the last time it was blank. */
  get recording(): InkRecording {
    let kept = this.ops.filter((o) => !this.undone.has(o.tag)).map((o) => o.op);
    let blank = this.fromBlank;
    const i = kept.map((o) => o.kind).lastIndexOf('clear');
    if (i >= 0) {
      kept = kept.slice(i + 1);
      blank = true;
    }
    return { version: RECORDING_VERSION, width: this.width, height: this.height, fromBlank: blank, ops: kept };
  }

  get isReplayable() {
    let hasStroke = false;
    for (let i = this.ops.length - 1; i >= 0; i--) {
      const item = this.ops[i];
      if (this.undone.has(item.tag)) continue;
      if (item.op.kind === 'stroke') {
        if (this.fromBlank) return true;
        hasStroke = true;
      } else if (item.op.kind === 'clear') {
        return hasStroke;
      }
    }
    return false;
  }
}

// MARK: Playback

/** What the player needs of the paper. */
export interface PlaybackSheet {
  evaporation: number;
  beginStroke(): void;
  applyStamps?(contact: StampList, seep: StampList, min: Vec2, max: Vec2, now: number): void;
  erase(a: { x: number; y: number }, b: { x: number; y: number }, radius: number): SheetBox | null;
  eraseBox(box: SheetBox): SheetBox | null;
  clear(): void;
}

/**
 * Writes a recording onto a blank sheet again, on a clock of its own that can run faster than
 * the original or stand still. Long pauses between strokes are shortened. `scale` maps the
 * recording's pixels onto a sheet of another resolution (the same paper size simulated finer
 * or coarser, as a browser does a sheet written on an iPad).
 */
export class InkPlayer {
  /** Seconds into the playback. */
  clock = 0;
  /** Length of the whole playback. */
  readonly duration: number;
  private starts: number[] = [];
  private index = 0;
  /** Samples (or rubber points) of the current op already used. */
  private used = 0;
  private strokeOpen = false;
  private strokeClock = 0;

  constructor(
    readonly recording: InkRecording,
    private scale = 1,
    private scaleY = scale,
  ) {
    let t = 0.4;
    let previous: RecordedOp | null = null;
    for (const op of recording.ops) {
      if (previous) {
        // The real pause, but never so long that nothing seems to happen, nor so short that two
        // strokes run together.
        const pause = op.at - (previous.at + opDuration(previous));
        t += Math.min(0.8, Math.max(0.18, pause));
      }
      this.starts.push(t);
      t += opDuration(op);
      previous = op;
    }
    this.duration = t + 0.4;
  }

  get isFinished() {
    return this.index >= this.recording.ops.length;
  }

  private sample(stroke: RecordedStroke, i: number, start: number): BrushSample {
    const f = stroke.samples, o = i * STROKE_STRIDE, kx = this.scale, ky = this.scaleY;
    return {
      time: start + f[o],
      position: [f[o + 1] * kx, f[o + 2] * ky],
      force: f[o + 3],
      altitude: f[o + 4],
      azimuth: [f[o + 5], f[o + 6]],
      isPencil: stroke.isPencil,
    };
  }

  /** Moves the clock on by `dt` and feeds the engine and the sheet what happened meanwhile.
   *  Returns areas the rubber changed, and whether the whole sheet changed. */
  advance(dt: number, engine: StrokeEngine, sheet: PlaybackSheet, stampNow?: number): { rubbed: SheetBox[]; cleared: boolean } {
    this.clock = Math.min(this.duration, this.clock + Math.max(0, dt));
    const rubbed: SheetBox[] = [];
    let cleared = false;
    const ops = this.recording.ops, kx = this.scale, ky = this.scaleY, kr = (kx + ky) * 0.5;
    const tickTo = (until: number) => {
      const span = Math.min(10, until - this.strokeClock);
      if (span <= 1e-6) {
        if (until > this.strokeClock) this.strokeClock = until;
        return;
      }
      const steps = Math.max(1, Math.ceil(span / (1 / 60)));
      const sub = span / steps;
      for (let s = 1; s <= steps; s++) engine.tick(sub, this.strokeClock + sub * s);
      this.strokeClock = until;
    };
    const flush = () => {
      if (!engine.hasPendingStamps || !sheet.applyStamps) return;
      const b = engine.takeStamps();
      if (b.contact.count > 0 || b.seep.count > 0) {
        sheet.applyStamps(b.contact, b.seep, b.min, b.max, stampNow ?? this.clock);
        rubbed.push({
          x0: Math.floor(b.min[0]) - 24,
          y0: Math.floor(b.min[1]) - 24,
          x1: Math.ceil(b.max[0]) + 24,
          y1: Math.ceil(b.max[1]) + 24,
        });
      }
    };
    while (this.index < ops.length && this.clock >= this.starts[this.index]) {
      const op = ops[this.index];
      const start = this.starts[this.index];
      const local = this.clock - start;
      let done = false;
      if (op.kind === 'stroke') {
        const stroke = op.stroke;
        const count = stroke ? Math.floor(stroke.samples.length / STROKE_STRIDE) : 0;
        if (!stroke || count === 0) {
          done = true;
        } else {
          if (!this.strokeOpen) {
            flush();
            this.apply(stroke, engine, sheet);
            sheet.beginStroke();
            const first = this.sample(stroke, 0, start);
            engine.begin(first, stroke.seed);
            this.strokeClock = first.time;
            this.used = 1;
            this.strokeOpen = true;
          }
          while (this.used < count && stroke.samples[this.used * STROKE_STRIDE] <= local) {
            const next = this.sample(stroke, this.used, start);
            // If the hand rested still before this sample, let it seep at its resting spot first.
            // Only up to a frame short of it, so the sample itself still moves over a real time step.
            if (next.time - this.strokeClock > 0.025) tickTo(next.time - 1 / 120);
            engine.move(next);
            tickTo(next.time);
            this.used++;
          }
          if (this.used >= count) {
            engine.end();
            this.strokeOpen = false;
            done = true;
          } else {
            // Resting brushes keep seeping on the playback's clock, sub-stepped so 4x/8x speeds keep full seep.
            tickTo(this.clock);
          }
        }
      } else if (op.kind === 'erase') {
        flush();
        const erase = op.erase;
        if (!erase) {
          done = true;
        } else {
          const stride = eraseStride(erase);
          const count = Math.floor(erase.points.length / stride);
          const v = erase.points;
          // Fold the last stroke's detail into the sheet first, or it would come back over what
          // is rubbed out when the next stroke begins.
          if (this.used === 0) sheet.beginStroke();
          while (this.used < count) {
            const o = this.used * stride;
            if (v[o] > local) break;
            if (erase.radius > 0) {
              const p = { x: v[o + 1] * kx, y: v[o + 2] * ky };
              const from = this.used > 0 ? { x: v[o - stride + 1] * kx, y: v[o - stride + 2] * ky } : p;
              const box = sheet.erase(from, p, erase.radius * kr);
              if (box) rubbed.push(box);
            } else {
              const box = sheet.eraseBox({
                x0: Math.round(v[o + 1] * kx),
                y0: Math.round(v[o + 2] * ky),
                x1: Math.round(v[o + 3] * kx),
                y1: Math.round(v[o + 4] * ky),
              });
              if (box) rubbed.push(box);
            }
            this.used++;
          }
          done = this.used >= count;
        }
      } else {
        flush();
        sheet.clear();
        cleared = true;
        done = true;
      }
      if (!done) break;
      this.index++;
      this.used = 0;
      if (this.index < ops.length && this.clock >= this.starts[this.index] && engine.hasPendingStamps && !sheet.applyStamps) {
        // Without a direct sheet flush callback, yield so the caller renders this op's stamps before the next op.
        break;
      }
    }
    return { rubbed, cleared };
  }

  /** Puts the brush in the state it was in when this stroke touched down. */
  private apply(stroke: RecordedStroke, engine: StrokeEngine, sheet: PlaybackSheet) {
    const b = engine.brush;
    b.kind = findBrush(stroke.brush?.id);
    b.scale = stroke.scale;
    b.sensitivity = stroke.sensitivity;
    b.stabilizer = stroke.stabilizer;
    b.load = stroke.load;
    if (Array.isArray(stroke.pigment) && stroke.pigment.length === 3) {
      b.pigment = [stroke.pigment[0], stroke.pigment[1], stroke.pigment[2]];
    }
    b.metal = stroke.metal ?? 0;
    engine.paper = findPaper(stroke.paperID);
    sheet.evaporation = stroke.evaporation;
  }
}
