// Port of apps/ios/Hanmo/Ink/StrokeEngine.swift.
//
// The tuft is modelled as a root (under the hand) dragging a tip behind it on a leash whose
// length grows with pressure and tilt. That single mechanism yields 藏锋/露锋 at the start of a
// stroke, 中锋 when upright, 侧锋 when the pen is laid over, and the lag of the hairs in turns.
import type { BrushState } from './brush';
import { PAPERS, type PaperKind, type Vec2 } from './models';

/** One reading of the pen (or a finger / mouse), already mapped into sheet pixels. */
export interface BrushSample {
  position: Vec2;
  /** Normalised force 0…1. Ignored when `isPencil` is false. */
  force: number;
  /** Radians above the sheet: π/2 is upright. */
  altitude: number;
  /** Direction the back of the pen leans towards, in sheet space. */
  azimuth: Vec2;
  /** Seconds. */
  time: number;
  isPencil: boolean;
}

/**
 * Floats per brush footprint; matches the instanced attributes of the stamp shaders:
 * tipRoot(4) radii(4) pigment(4) misc(4) extra(4: feather, gold film thickness).
 */
export const STAMP_FLOATS = 20;

/** A growable list of footprints, packed for upload. */
export class StampList {
  data = new Float32Array(STAMP_FLOATS * 64);
  count = 0;

  push(values: ArrayLike<number>) {
    if ((this.count + 1) * STAMP_FLOATS > this.data.length) {
      const next = new Float32Array(this.data.length * 2);
      next.set(this.data);
      this.data = next;
    }
    this.data.set(values, this.count * STAMP_FLOATS);
    this.count++;
  }

  clear() {
    this.count = 0;
  }

  /** Any of the footprints lays down gold (泥金). */
  get hasGold() {
    for (let i = 0; i < this.count; i++) if (this.data[i * STAMP_FLOATS + 17] > 0) return true;
    return false;
  }

  get isEmpty() {
    return this.count === 0;
  }

  get view() {
    return this.data.subarray(0, this.count * STAMP_FLOATS);
  }
}

export interface StampBatch {
  contact: StampList;
  seep: StampList;
  min: Vec2;
  max: Vec2;
}

/** Seconds the momentum of a hand with no force sensor lasts once it slows down… */
const LIFT_TIME = 0.12;
/** …and how much longer in the strokes that are flicked off the paper: 撇, 提 and 钩. */
const FLICK_TIME = 0.16;
/**
 * Where the hairs come to rest from the root when nothing tells how the brush is held: up and to
 * the left, as in a right hand.
 */
const LEAN: Vec2 = [-0.62, -0.78];
/** A pen's way into a stroke (露锋): the brush is fully down after this many seconds held still… */
const ENTRY_TIME = 0.12;
/** …or after travelling this share of the brush's full width. */
const ENTRY_LENGTH = 0.3;
/**
 * How far a pen's hairs run on past where it left the glass, against a finger's. The pen has
 * already told how it lifted, so they need not guess as far.
 */
const PEN_CARRY = 0.6;

const len = (x: number, y: number) => Math.hypot(x, y);
const clamp = (v: number, a: number, b: number) => Math.min(b, Math.max(a, v));

export class StrokeEngine {
  paper: PaperKind = PAPERS[0];
  pxPerCM = 36;
  isActive = false;

  private stamps = new StampList();
  private seepStamps = new StampList();
  private boundsMin: Vec2 = [Infinity, Infinity];
  private boundsMax: Vec2 = [-Infinity, -Infinity];

  private root: Vec2 = [0, 0];
  private aim: Vec2 = [0, 0];
  private tip: Vec2 = [0, 0];
  private width = 1;
  private press = 0;
  /** 0…1: how far a hand with no force sensor has sunk the brush in by lingering (顿笔). */
  private dwell = 0;
  private axis: Vec2 = [0, -1];
  private speed = 0;
  private lastTime = 0;
  private startTime = 0;
  private distance = 0;
  private _seed = 0;
  private isPencil = false;
  private lastSample: BrushSample | null = null;
  private scratch = new Float32Array(STAMP_FLOATS);
  /** The speed the hand had a moment ago: what carries the brush on as it lifts. */
  private momentum = 0;
  private heading: Vec2 = [0, 1];
  private pendingStep = 0;
  /**
   * 0…1: how far a pen has come into the stroke (露锋). A brush lands on the very point of its
   * hairs, so the footprint opens from nothing over the first stretch however hard the pen hits
   * the glass; held still, it opens in place instead.
   */
  private entry = 1;

  constructor(readonly brush: BrushState) {}

  get hasPendingStamps() {
    return this.stamps.count > 0 || this.seepStamps.count > 0;
  }

  private get maxWidth() {
    return Math.max(2, this.brush.maxWidthCM * this.pxPerCM);
  }
  private get softness() {
    return this.brush.kind.softness;
  }

  /** Hands over what was laid down since the last call; the lists are reused next time. */
  takeStamps(): StampBatch {
    const out: StampBatch = {
      contact: this.stamps,
      seep: this.seepStamps,
      min: [...this.boundsMin] as Vec2,
      max: [...this.boundsMax] as Vec2,
    };
    // Swap in fresh lists so the caller can read the old ones.
    this.stamps = this.spare[0];
    this.seepStamps = this.spare[1];
    this.stamps.clear();
    this.seepStamps.clear();
    this.spare = [out.contact, out.seep];
    this.boundsMin = [Infinity, Infinity];
    this.boundsMax = [-Infinity, -Infinity];
    return out;
  }
  private spare: [StampList, StampList] = [new StampList(), new StampList()];

  // MARK: Sensor mapping

  private targetPress(s: BrushSample) {
    if (s.isPencil) {
      const k = this.brush.sensitivity;
      const gain = 0.6 + 1.3 * k + 0.25 * this.softness;
      return Math.min(1, Math.pow(Math.max(0, s.force) * gain, 1.9 - 0.7 * k));
    }
    // No force sensor: slower movement presses harder. The brush comes down as it sets off, so
    // a stroke begins at a point (露锋), or settles where it stands if the hand waits.
    const ease = Math.min(1, Math.max((s.time - this.startTime) / 0.3, this.distance / (0.35 * this.maxWidth)));
    const p = Math.max(0.1, 0.56 - 0.3 * Math.min(1, this.speed / (this.pxPerCM * 45)));
    // Holding the brush where it is presses it in, up to the full width.
    return (p + (1 - p) * this.dwell) * (0.12 + 0.88 * ease);
  }

  /**
   * Without a force sensor, staying put is the only way to press: the brush sinks in while it
   * is held still, keeps its weight through a slow drag, and rises again as the hand speeds up.
   */
  private settle(dt: number) {
    if (this.isPencil) return;
    const cm = this.speed / this.pxPerCM;
    const still = 1 - Math.min(1, cm / 2);
    const hurry = clamp((cm - 5) / 25, 0, 1);
    this.dwell = clamp(this.dwell + dt * (still / 0.9 - hurry / 0.3), 0, 1);
  }

  /** How far the pen is laid over: 0 at a normal writing angle, 1 when nearly flat. */
  private tilt(s: BrushSample) {
    if (!s.isPencil) return 0;
    return clamp((Math.cos(s.altitude) - 0.55) / 0.4, 0, 1);
  }

  private footprintWidth(press: number, tilt: number) {
    return this.maxWidth * (0.045 + 0.955 * press) * (1 + 0.6 * tilt) * this.entry;
  }

  /** See `entry`. A finger has its own way in, through `targetPress`. */
  private entryAt(time: number) {
    if (!this.isPencil) return 1;
    const e = clamp(Math.max((time - this.startTime) / ENTRY_TIME, this.distance / (ENTRY_LENGTH * this.maxWidth)), 0, 1);
    return e * (2 - e);
  }

  // MARK: Stroke lifecycle

  /** Random phase of the bristle pattern for the current stroke. */
  /**
   * How the brush lies on the paper, for drawing it: the pressure (0–1), the root (where the
   * hairs come down onto the paper, the head of the line), the tip trailing behind it, and the
   * width of the footprint at the root, in sheet px. Null while the brush is off the paper.
   */
  get pose(): { press: number; root: Vec2; tip: Vec2; width: number } | null {
    if (!this.isActive) return null;
    return { press: this.press, root: [...this.root], tip: [...this.tip], width: this.width };
  }

  get seed() {
    return this._seed;
  }

  /** `seed` repeats a recorded stroke's bristle pattern; leave it out for a fresh one. */
  begin(s: BrushSample, seed?: number) {
    this.isActive = true;
    this.lastSample = { ...s, position: [...s.position], azimuth: [...s.azimuth] };
    this.isPencil = s.isPencil;
    this.root = [...s.position];
    this.aim = [...s.position];
    this.tip = [...s.position];
    this.lastTime = s.time;
    this.startTime = s.time;
    this.speed = 0;
    this.distance = 0;
    this.dwell = 0;
    this.momentum = 0;
    this.heading = [0, 1];
    this.pendingStep = 0;
    this._seed = seed ?? Math.random();
    this.entry = this.entryAt(s.time);
    this.press = this.targetPress(s) * 0.5;
    this.width = this.footprintWidth(this.press, this.tilt(s));
    const al = len(s.azimuth[0], s.azimuth[1]);
    this.axis = al > 0.1 ? [s.azimuth[0] / al, s.azimuth[1] / al] : [0.5, 0.86];
    this.deposit(this.root, this.tip, this.width, 0);
  }

  move(s: BrushSample) {
    if (!this.isActive) return;
    const rawDT = s.time - this.lastTime;
    this.lastSample = { ...s, position: [...s.position], azimuth: [...s.azimuth] };
    const dt = Math.min(0.05, Math.max(1 / 480, rawDT));
    if (s.time > this.lastTime) this.lastTime = s.time;

    // Stabiliser: follow the hand through a low-pass filter.
    const steady = this.brush.stabilizer * this.brush.stabilizer * 0.11;
    if (steady > 0.0005) {
      const k = 1 - Math.exp(-dt / steady);
      this.aim = [this.aim[0] + (s.position[0] - this.aim[0]) * k, this.aim[1] + (s.position[1] - this.aim[1]) * k];
    } else {
      this.aim = [...s.position];
    }
    // Drag of the hairs on the paper: rough paper and soft brushes trail the hand more.
    // Gold paste is stiffer than ink and holds them back further.
    const tau = (0.004 + 0.03 * this.paper.friction * (0.5 + this.softness)) * (1 + 0.5 * this.brush.body);
    const kr = 1 - Math.exp(-dt / tau);
    const newRoot: Vec2 = [this.root[0] + (this.aim[0] - this.root[0]) * kr, this.root[1] + (this.aim[1] - this.root[1]) * kr];

    this.settle(dt);
    this.entry = this.entryAt(s.time);
    // The pen knocks against the glass as it lands: on the way in, pressure builds more slowly,
    // so the jolt does not swell the head of the stroke. Easing off, the hairs spring back
    // together quicker than pressing spreads them, so a stroke thins as soon as the hand lightens.
    const target = this.targetPress(s);
    const lag = target > this.press ? 0.028 + 0.05 * (1 - this.entry) : 0.018;
    this.press += (target - this.press) * (1 - Math.exp(-dt / lag));
    const tiltAmount = this.tilt(s);
    const newWidth = this.footprintWidth(this.press, tiltAmount);
    const leash = newWidth * (0.85 + 1.3 * tiltAmount) * (0.8 + 0.4 * this.softness);

    // The tip is dragged behind the root…
    let newTip: Vec2 = [...this.tip];
    const bx = newTip[0] - newRoot[0], by = newTip[1] - newRoot[1];
    const bl = len(bx, by);
    if (bl > leash) newTip = [newRoot[0] + (bx / bl) * leash, newRoot[1] + (by / bl) * leash];
    // …and a tilted brush lays its hairs out away from the handle.
    const al = len(s.azimuth[0], s.azimuth[1]);
    if (tiltAmount > 0.01 && al > 0.1) {
      const rest: Vec2 = [newRoot[0] - (s.azimuth[0] / al) * leash, newRoot[1] - (s.azimuth[1] / al) * leash];
      const k = tiltAmount * (1 - Math.exp(-dt / 0.05));
      newTip = [newTip[0] + (rest[0] - newTip[0]) * k, newTip[1] + (rest[1] - newTip[1]) * k];
    }
    if (!this.isPencil) {
      // No telling how the brush is held: the hairs drift to where a right hand rests them, which
      // cuts the head of a stroke at a slant and turns its end over when the hand pauses.
      const k = 0.35 * (1 - Math.exp(-dt / 0.05));
      newTip = [newTip[0] + (newRoot[0] + LEAN[0] * leash * 0.9 - newTip[0]) * k, newTip[1] + (newRoot[1] + LEAN[1] * leash * 0.9 - newTip[1]) * k];
    }

    const sx = newRoot[0] - this.root[0], sy = newRoot[1] - this.root[1];
    const segLength = len(sx, sy);
    if (segLength > 0.25) {
      const totalStep = segLength + this.pendingStep;
      this.pendingStep = 0;
      this.heading = [sx / segLength, sy / segLength];
      this.speed += (segLength / dt - this.speed) * 0.35;
      const spacing = Math.max(0.75, Math.min(this.width, newWidth) * 0.09);
      const count = Math.max(1, Math.ceil(segLength / spacing));
      const distStep = segLength / count;
      const inkStep = totalStep / count;
      for (let i = 1; i <= count; i++) {
        const t = i / count;
        const r: Vec2 = [this.root[0] + sx * t, this.root[1] + sy * t];
        const tp: Vec2 = [this.tip[0] + (newTip[0] - this.tip[0]) * t, this.tip[1] + (newTip[1] - this.tip[1]) * t];
        const w = this.width + (newWidth - this.width) * t;
        this.distance += distStep;
        this.deposit(r, tp, w, inkStep);
      }
      this.root = newRoot;
      this.tip = newTip;
      this.width = newWidth;
    } else if (len(this.aim[0] - this.root[0], this.aim[1] - this.root[1]) > 0.35 && segLength > 1e-4) {
      // High-rate slow drag: keep advancing root smoothly instead of freezing in place.
      this.heading = [sx / segLength, sy / segLength];
      this.speed += (segLength / dt - this.speed) * 0.35;
      this.root = newRoot;
      this.tip = newTip;
      this.width = newWidth;
      this.distance += segLength;
      this.pendingStep += segLength;
      const spacing = Math.max(0.75, newWidth * 0.09);
      if (this.pendingStep >= spacing) {
        this.deposit(this.root, this.tip, this.width, this.pendingStep);
        this.pendingStep = 0;
      }
    } else {
      // Barely moving: let pressure and tilt reshape the footprint in place.
      this.tip = [newTip[0] + (this.root[0] - newRoot[0]), newTip[1] + (this.root[1] - newRoot[1])];
      this.width = newWidth;
      this.speed *= Math.pow(0.9, dt * 120);
      // Pressing down in place (顿笔) spreads the hairs over fresh paper.
      this.deposit(this.root, this.tip, this.width, 0);
    }
    const last = LIFT_TIME + FLICK_TIME * this.flick;
    this.momentum = Math.max(this.speed, this.momentum * Math.exp(-dt / last));
  }

  /** 0…1: how much the stroke is one that ends in a flick, those that leave to the left or upwards. */
  private get flick() {
    const f = clamp((Math.max(-this.heading[0], -this.heading[1]) - 0.2) / 0.4, 0, 1);
    return f * f * (3 - 2 * f);
  }

  /**
   * A pen says when it is lifting by its force; a finger or a mouse does not. So the brush is
   * taken to leave the paper as the hand was moving: it runs on from where the hairs had got to,
   * through where the hand left and as far again as its momentum carries, thinning to a point
   * (出锋). A hand that stopped first has no momentum, and leaves a full end.
   */
  private flickOff(to: Vec2, endWidth = 0, carryScale = 1) {
    const w = this.width;
    const gx = to[0] - this.root[0], gy = to[1] - this.root[1];
    const gap = len(gx, gy);
    // Pressure still on as it lifts holds the hairs together: they carry on less far.
    const carry = Math.min(1.6 * w, this.momentum * 0.035 * (1 + 1.8 * this.flick)) * carryScale * (1 - endWidth);
    const span = gap + carry;
    if (span < 1) return;
    // The hairs run behind the hand: first to where it left, then straight on.
    const along: Vec2 = gap > 0.3 * w ? [gx / gap, gy / gap] : this.heading;
    // A brush lifted nearly where it stood leaves its whole footprint.
    const sharp = Math.min(1, span / (0.5 * w));
    const count = Math.max(2, Math.ceil(span / Math.max(0.75, w * 0.07)));
    const stepLength = span / count;
    const r: Vec2 = [...this.root];
    let tp: Vec2 = [...this.tip];
    for (let i = 1; i <= count; i++) {
      const f = 1 - sharp * (1 - endWidth) * (1 - Math.max(0.07, Math.pow(1 - i / count, 1.15)));
      const wi = w * f;
      r[0] += along[0] * stepLength;
      r[1] += along[1] * stepLength;
      const bx = tp[0] - r[0], by = tp[1] - r[1];
      const bl = len(bx, by);
      const leash = wi * 0.85;
      if (bl > leash) tp = [r[0] + (bx / bl) * leash, r[1] + (by / bl) * leash];
      this.distance += stepLength;
      this.deposit([...r], tp, wi, stepLength);
    }
    this.root = r;
    this.tip = tp;
  }

  /**
   * Called every frame while the brush rests on the sheet: ink keeps seeping out of a loaded
   * brush, so lingering on absorbent paper grows a blot.
   */
  tick(dt: number, now: number) {
    if (!this.isActive) return;
    const step = Math.max(0, dt);
    // Input events stop when the hand stops, but the hairs keep catching up with it.
    if (this.lastSample && now - this.lastTime > 0.02) {
      this.move({ ...this.lastSample, time: now });
    }
    const absorb = this.paper.absorbency;
    const still = Math.max(0, 1 - this.speed / (this.pxPerCM * 6));
    // A hand still moving sets the speed itself; only one coming to rest lets it fall away.
    if (still <= 0.01) return;
    this.speed *= Math.pow(0.8, step * 60);
    if (this.brush.load <= 0.04) return;
    // Ink only starts to seep once the brush has stood a moment, not the instant it lands.
    const rate = step * still * this.brush.load * clamp((now - this.startTime) / 0.15, 0, 1);
    // Gold paste stays where it is put.
    const runny = 1 - this.brush.body;
    if (runny > 0) {
      this.seep(this.root, this.tip, this.width, rate * runny * (0.6 + 1.2 * absorb), rate * runny * (0.5 + 3.0 * absorb));
      this.consume(this.width * this.width * rate * runny * 1.5);
    }
  }

  end() {
    if (!this.isActive) return;
    if (this.pendingStep > 0) {
      this.deposit(this.root, this.tip, this.width, this.pendingStep);
      this.pendingStep = 0;
    }
    // The stabiliser runs behind the hand: let the line arrive where the pen left.
    const held = this.lastSample;
    if (held && this.isPencil && len(this.aim[0] - held.position[0], this.aim[1] - held.position[1]) > 1.5) {
      const h = { ...held, position: [...held.position] as Vec2, azimuth: [...held.azimuth] as Vec2 };
      for (let i = 0; i < 10 && len(this.aim[0] - h.position[0], this.aim[1] - h.position[1]) > 0.75; i++) {
        h.time = this.lastTime + 1 / 120;
        // Lifting off: the pressure is on its way to nothing.
        h.force *= 0.8;
        this.move(h);
      }
    }
    const last = this.lastSample;
    if (last) {
      if (this.isPencil) {
        // The hairs trail the pen, so they are still short of where it left the glass: run them
        // on to there, letting the footprint go as the pressure went. A pen eased off as it
        // flew leaves a point (出锋); one lifted where it stood, still pressing, its full end.
        const press = this.targetPress(last);
        this.flickOff(last.position, Math.min(1, press / Math.max(0.02, this.press)), PEN_CARRY);
      } else {
        this.flickOff(last.position);
      }
    }
    this.isActive = false;
  }

  cancel() {
    this.isActive = false;
    this.takeStamps();
  }

  // MARK: Deposition

  private get speedN() {
    return Math.min(1.5, this.speed / (this.pxPerCM * 60));
  }

  /** 0 = every hair wet, 1 = only the wettest hairs still leave their tracks. */
  private get currentDryness() {
    const load = this.brush.load;
    const empty = clamp((0.5 - load) / 0.5, 0, 1);
    const base = 0.78 * Math.pow(empty, 1.4);
    const hurry = this.speedN * (0.1 + 0.3 * empty);
    const last = 0.35 * (1 - Math.min(1, load / 0.04));
    return Math.min(1.35, Math.max(0, base + hurry + (this.paper.grain - 0.5) * 0.2 + last));
  }

  private deposit(r: Vec2, tp: Vec2, w: number, stepLength: number) {
    const load = this.brush.load;
    if (load <= 0.003) return;
    const absorb = this.paper.absorbency;
    const pg = this.brush.pigment;
    const thin = Math.min(1.35, Math.max(0.9, 1.35 - 0.15 * Math.max(pg[0], pg[1], pg[2])));
    // The tone holds while there is ink to spare, then greys a little as the hairs dry out.
    const pigment = 2.6 * (0.55 + 0.45 * Math.min(1, load / 0.3));
    // Past about three-quarters full the brush is dripping wet and floods the paper (涨墨).
    // The point of the hairs, the first to land, carries less water than the belly.
    const inkWater = ((0.06 + 1.4 * load * load + 3.2 * Math.max(0, load - 0.75)) * (0.7 + 0.5 * absorb) * thin * (0.35 + 0.65 * this.entry)) / (1 + 0.5 * this.speedN);
    // Gold carries just enough water to glisten until it dries: less than the fibres hold, so
    // it never runs.
    const body = this.brush.body;
    const water = inkWater + (0.22 - inkWater) * body;
    this.instance(r, tp, w, pigment, water, false);
    this.stamps.push(this.scratch);
    // A dry brush only touches here and there, so it gives up its last ink slowly.
    const touching = Math.max(0.2, 1 - 0.8 * this.currentDryness);
    this.consume(stepLength * w * (0.45 + 1.1 * load) * touching * (1 + 0.25 * body));
  }

  private consume(area: number) {
    const reservoir = 22 * this.maxWidth * this.maxWidth * this.brush.kind.capacity;
    this.brush.load = Math.max(0, this.brush.load - area / reservoir);
  }

  private seep(r: Vec2, tp: Vec2, w: number, pigment: number, water: number) {
    if (this.brush.load <= 0.003) return;
    this.instance(r, tp, w, pigment, water, true);
    this.seepStamps.push(this.scratch);
  }

  private instance(r: Vec2, tp: Vec2, w: number, pigment: number, water: number, seep: boolean) {
    const dryness = this.currentDryness;
    const rootRadius = Math.max(0.6, w * 0.5);
    const tipRadius = Math.max(0.4, w * 0.11);
    const dx = r[0] - tp[0], dy = r[1] - tp[1];
    const dl = len(dx, dy);
    if (dl > 0.5) this.axis = [dx / dl, dy / dl];
    const pg = this.brush.dye;
    const body = this.brush.body;
    const feather = ((this.paper.absorbency * Math.min(1, water / 1.5) * 5 * this.pxPerCM) / 36) * (1 - body);
    const pad = rootRadius + 4 + feather;
    // Edge raggedness grows as the hairs dry, in proportion to how rough the paper is.
    const rough = Math.min(1.2, this.paper.grain * (0.12 + 1.7 * dryness)) * (1 - 0.45 * body);
    this.boundsMin = [Math.min(this.boundsMin[0], r[0] - pad, tp[0] - pad), Math.min(this.boundsMin[1], r[1] - pad, tp[1] - pad)];
    this.boundsMax = [Math.max(this.boundsMax[0], r[0] + pad, tp[0] + pad), Math.max(this.boundsMax[1], r[1] + pad, tp[1] + pad)];
    const s = this.scratch;
    s[0] = tp[0]; s[1] = tp[1]; s[2] = r[0]; s[3] = r[1];
    s[4] = tipRadius; s[5] = rootRadius; s[6] = seep ? 0 : dryness; s[7] = this.distance;
    s[8] = pg[0] * pigment; s[9] = pg[1] * pigment; s[10] = pg[2] * pigment; s[11] = water;
    // A seeping brush soaks in everywhere, with no bristle gaps.
    s[12] = seep ? 0 : rough; s[13] = this._seed; s[14] = this.axis[0]; s[15] = this.axis[1];
    s[16] = feather;
    s[17] = 4.2 * this.brush.metal * (0.6 + 0.4 * Math.min(1, this.brush.load / 0.3)); s[18] = 0; s[19] = 0;
  }
}
