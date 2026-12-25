// Port of DeskSession (apps/ios/Hanmo/Models/DeskSession.swift): the brush, ink and pen settings,
// kept in localStorage between visits.
import { host } from './host';
import { BrushState, defaultInk, findBrush, inkMetal, inkPigment, type BrushKind, type InkSettings } from '@hanmo/core';

const read = <T,>(key: string, fallback: T): T => {
  try {
    const v = host.kv.get(`hanmo.${key}`);
    return v === null ? fallback : (JSON.parse(v) as T);
  } catch {
    return fallback;
  }
};
const write = (key: string, value: unknown) => host.kv.set(`hanmo.${key}`, JSON.stringify(value));

/** How the rubber takes ink off: under a round tip, or a whole guide cell at a touch. */
export type EraserMode = 'free' | 'cell';

export interface SessionState {
  brush: BrushKind;
  brushScale: number;
  ink: InkSettings;
  pressure: number;
  stabilizer: number;
  waterEpoch: number;
  /** The rubber is in the hand instead of the brush. Not kept between visits. */
  erasing: boolean;
  eraserMode: EraserMode;
  /** Width of the round rubber on the paper, in centimetres. */
  eraserSize: number;
  /** Ink on the brush, refreshed a few times a second for the gauge. */
  load: number;
}

export class DeskSession {
  readonly brushState = new BrushState();
  private state: SessionState;
  private listeners = new Set<() => void>();
  private timer: number;

  constructor() {
    this.state = {
      brush: findBrush(read<string | null>('brush', null)),
      brushScale: read('brushScale', 1),
      ink: read('ink', defaultInk()),
      pressure: read('pressure', 0.35),
      stabilizer: read('stabilizer', 0.25),
      waterEpoch: 0,
      erasing: false,
      eraserMode: read<EraserMode>('eraserMode', 'free'),
      eraserSize: read('eraserSize', 1.6),
      load: 0,
    };
    const b = this.brushState;
    b.kind = this.state.brush;
    b.scale = this.state.brushScale;
    b.sensitivity = this.state.pressure;
    b.stabilizer = this.state.stabilizer;
    b.poolPigment = inkPigment(this.state.ink);
    b.pigment = [...b.poolPigment];
    b.metal = b.poolMetal = inkMetal(this.state.ink);
    this.timer = window.setInterval(() => {
      if (Math.abs(b.load - this.state.load) > 0.004) this.set({ load: b.load });
    }, 120);
  }

  dispose() {
    clearInterval(this.timer);
  }

  subscribe = (l: () => void) => {
    this.listeners.add(l);
    return () => this.listeners.delete(l);
  };
  get = () => this.state;

  private set(patch: Partial<SessionState>) {
    this.state = { ...this.state, ...patch };
    for (const l of this.listeners) l();
  }

  setBrush(brush: BrushKind) {
    // A brush taken fresh from the rest is dry.
    if (brush.id !== this.state.brush.id) this.brushState.load = 0;
    this.brushState.kind = brush;
    write('brush', brush.id);
    this.set({ brush, load: this.brushState.load });
  }

  setBrushScale(v: number) {
    this.brushState.scale = v;
    write('brushScale', v);
    this.set({ brushScale: v });
  }

  setInk(ink: InkSettings) {
    this.brushState.poolPigment = inkPigment(ink);
    this.brushState.poolMetal = inkMetal(ink);
    write('ink', ink);
    this.set({ ink });
  }

  setPressure(v: number) {
    this.brushState.sensitivity = v;
    write('pressure', v);
    this.set({ pressure: v });
  }

  setStabilizer(v: number) {
    this.brushState.stabilizer = v;
    write('stabilizer', v);
    this.set({ stabilizer: v });
  }

  setErasing(v: boolean) {
    this.set({ erasing: v });
  }

  setEraserMode(v: EraserMode) {
    write('eraserMode', v);
    this.set({ eraserMode: v });
  }

  setEraserSize(v: number) {
    write('eraserSize', v);
    this.set({ eraserSize: v });
  }

  /** 换一盂清水 */
  changeWater() {
    this.brushState.waterMurk = [0, 0, 0];
    this.set({ waterEpoch: this.state.waterEpoch + 1 });
  }
}
