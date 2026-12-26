// Port of apps/ios/Hanmo/Ink/DemoScript.swift: scripted strokes with pen-like pressure, tilt and
// timing, for judging the ink without a pen in the hand. Open the web desk with `?demo`.
import { absorbance, INK_COLORS, type Vec2 } from './models';
import type { BrushSample, StrokeEngine } from './stroke';

export interface DemoStroke {
  /** Path in sheet fractions (0…1). */
  points: Vec2[];
  duration: number;
  force: (t: number) => number;
  load?: number;
  altitude?: number;
  hold?: number;
  dilution?: number;
  pause?: number;
}

export function line(a: Vec2, b: Vec2, bow = 0, steps = 24): Vec2[] {
  const d: Vec2 = [b[0] - a[0], b[1] - a[1]];
  const n: Vec2 = [-d[1], d[0]];
  const out: Vec2[] = [];
  for (let i = 0; i <= steps; i++) {
    const t = i / steps;
    const s = bow * Math.sin(t * Math.PI);
    out.push([a[0] + d[0] * t + n[0] * s, a[1] + d[1] * t + n[1] * s]);
  }
  return out;
}

export const DEMO_SUITE: DemoStroke[] = [
  // 横：顿笔起，提笔行，顿笔收
  { points: line([0.06, 0.12], [0.4, 0.1], -0.02), duration: 1.1, force: (t) => (t < 0.12 ? 0.42 : t > 0.86 ? 0.44 : 0.26), load: 0.72, hold: 0.15 },
  // 竖：悬针
  { points: line([0.5, 0.04], [0.5, 0.4]), duration: 1.0, force: (t) => (t < 0.1 ? 0.4 : 0.34 * Math.pow(Math.max(0, 1 - (t - 0.1) / 0.9), 0.8)), load: 0.72, hold: 0.1 },
  // 撇
  { points: line([0.74, 0.05], [0.58, 0.36], -0.08), duration: 0.5, force: (t) => 0.45 * Math.pow(1 - t, 1.2) + 0.02, load: 0.7 },
  // 捺
  { points: line([0.76, 0.08], [0.96, 0.36], -0.07), duration: 0.9, force: (t) => (t < 0.75 ? 0.1 + 0.5 * t : 0.475 * Math.pow(Math.max(0, (1 - t) / 0.25), 1.4)), load: 0.7 },
  // 点
  { points: line([0.88, 0.07], [0.905, 0.11], 0, 8), duration: 0.25, force: (t) => 0.15 + 0.4 * Math.sin(t * Math.PI), load: 0.7 },
  // 疾笔：墨少而快，出飞白
  { points: line([0.05, 0.5], [0.6, 0.46], 0.03), duration: 0.28, force: () => 0.38, load: 0.3 },
  // 长线：一笔写到墨尽
  {
    points: [
      ...line([0.05, 0.6], [0.95, 0.58], 0.02, 60),
      ...line([0.95, 0.58], [0.05, 0.68], 0.02, 60).slice(1),
      ...line([0.05, 0.68], [0.95, 0.76], 0.02, 60).slice(1),
    ],
    duration: 3.6,
    force: () => 0.36,
    load: 0.26,
  },
  // 涨墨：饱墨停笔再缓行
  { points: line([0.1, 0.88], [0.4, 0.87]), duration: 1.6, force: () => 0.36, load: 1.0, hold: 1.2 },
  // 淡墨两笔相叠
  { points: line([0.55, 0.84], [0.92, 0.86], 0.03), duration: 0.9, force: () => 0.42, load: 0.7, dilution: 0.07 },
  { points: line([0.66, 0.78], [0.8, 0.94]), duration: 0.7, force: () => 0.42, load: 0.7, dilution: 0.07 },
  // 侧锋：放倒笔杆横扫
  { points: line([0.68, 0.44], [0.94, 0.47]), duration: 0.7, force: () => 0.3, load: 0.5, altitude: 0.35 },
];

/** Feeds a list of strokes to the engine in real time. */
export class DemoPlayer {
  private index = 0;
  private started: number | null = null;
  private basePigment: [number, number, number] | null = null;
  private baseMetal = 0;
  private baseSensitivity = 0.35;
  private baseLoad: number | null = null;

  constructor(
    private strokes: DemoStroke[],
    private size: Vec2,
    /** Called before each stroke begins (the renderer starts a fresh stroke layer). */
    private onBegin: () => void,
    /** Called after each stroke ends. */
    private onEnd: () => void = () => {},
  ) {}

  get isFinished() {
    return this.index >= this.strokes.length;
  }

  private sample(stroke: DemoStroke, t: number, time: number): BrushSample {
    if (stroke.points.length === 1) {
      const a = stroke.points[0];
      return {
        position: [a[0] * this.size[0], a[1] * this.size[1]],
        force: stroke.force(t),
        altitude: stroke.altitude ?? 1.1,
        azimuth: [0.6, 0.8],
        time,
        isPencil: true,
      };
    }
    const f = t * (stroke.points.length - 1);
    const i = Math.min(stroke.points.length - 2, Math.floor(f));
    const a = stroke.points[i], b = stroke.points[i + 1];
    const k = f - i;
    return {
      position: [(a[0] + (b[0] - a[0]) * k) * this.size[0], (a[1] + (b[1] - a[1]) * k) * this.size[1]],
      force: stroke.force(t),
      altitude: stroke.altitude ?? 1.1,
      azimuth: [0.6, 0.8],
      time,
      isPencil: true,
    };
  }

  restore(engine: StrokeEngine) {
    if (this.basePigment) {
      engine.brush.pigment = this.basePigment;
      engine.brush.metal = this.baseMetal;
      engine.brush.sensitivity = this.baseSensitivity;
      this.basePigment = null;
    }
    if (this.baseLoad !== null) {
      engine.brush.load = this.baseLoad;
      this.baseLoad = null;
    }
  }

  cancel(engine: StrokeEngine) {
    engine.cancel();
    this.restore(engine);
    this.index = this.strokes.length;
  }

  advance(engine: StrokeEngine, now: number) {
    if (this.isFinished) return;
    const stroke = this.strokes[this.index];
    if (stroke.points.length === 0) {
      this.index++;
      return;
    }
    const hold = stroke.hold ?? 0;
    if (this.started === null) {
      this.started = now;
      if (this.baseLoad === null) this.baseLoad = engine.brush.load;
      if (stroke.load !== undefined) engine.brush.load = stroke.load;
      // Always the same thick black ink, whatever the desk is set to.
      const a = absorbance(INK_COLORS[0].rgb);
      const dil = stroke.dilution ?? 1;
      this.basePigment = [...engine.brush.pigment];
      this.baseMetal = engine.brush.metal;
      engine.brush.metal = 0;
      this.baseSensitivity = engine.brush.sensitivity;
      engine.brush.sensitivity = 1;
      engine.brush.pigment = [a[0] * 0.66 * dil, a[1] * 0.66 * dil, a[2] * 0.66 * dil];
      this.onBegin();
      engine.begin(this.sample(stroke, 0, now));
      return;
    }
    const elapsed = now - this.started;
    if (elapsed <= hold) {
      engine.move(this.sample(stroke, 0, now));
    } else if (elapsed <= hold + stroke.duration) {
      engine.move(this.sample(stroke, (elapsed - hold) / Math.max(1e-4, stroke.duration), now));
    } else if (engine.isActive) {
      engine.move(this.sample(stroke, 1, now));
      engine.end();
      if (this.basePigment) {
        engine.brush.pigment = this.basePigment;
        engine.brush.metal = this.baseMetal;
        this.basePigment = null;
      }
      engine.brush.sensitivity = this.baseSensitivity;
      this.onEnd();
    } else if (elapsed > hold + stroke.duration + (stroke.pause ?? 0.35)) {
      this.index++;
      this.started = null;
      if (this.isFinished) this.restore(engine);
    }
  }
}
