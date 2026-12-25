// Port of apps/ios/Hanmo/Inkstone/InkstoneView.swift: dip the brush in the pool (蘸墨), stir it,
// and draw it over the wall to press out the excess (逼墨). With `water` it is the bowl of clear
// water for rinsing the brush.
import type { BrushState, Vec2 } from '@hanmo/core';
import { drawFullscreen, formats, FULLSCREEN_VS, Program, Target, type GL } from './gl';
import * as S from './shaders/inkstone';

const GRID = 192;
const FILM_GRID = 640;
const POOL_RADIUS = 0.6;
const OUTER_RADIUS = 0.95;
/** Physical diameter the view represents, for sizing the tuft. */
const DIAMETER_CM = 15;

/** Every program a bowl uses, for building them ahead of the first desk. */
export const inkstoneShaders = (): [string, string][] =>
  [S.ADVECT_FS, S.DIVERGENCE_FS, S.JACOBI_FS, S.PROJECT_FS, S.DYE_FS, S.FILM_FS, S.WAVE_FS, S.RENDER_FS].map((fs): [string, string] => [FULLSCREEN_VS, fs]);

const len = (x: number, y: number) => Math.hypot(x, y);
const now = () => performance.now() / 1000;

/**
 * One bowl, simulated and drawn in a shared context. Its owner hands it pointer events (with
 * `locate` turning them into the bowl's uv), calls `step` once a frame while `active`, and `draw`
 * wherever the bowl is to be shown.
 */
export class Inkstone {
  /** Radius of the liquid, as a fraction of the bowl's. */
  static readonly POOL_RADIUS = POOL_RADIUS;
  private programs: Record<string, Program>;
  private vao: WebGLVertexArrayObject;
  private vel: Target[];
  private prs: Target[];
  private dye: Target[];
  private wave: Target[];
  private film: Target[];
  private dvg: Target;

  private tipUV: Vec2 = [0.5, 0.5];
  private velocity: Vec2 = [0, 0];
  private direction: Vec2 = [0.5, 0.86];
  private foreshorten = 0.75;
  private press = 0;
  private height = 1;
  private tuftVisible = false;
  private touching = false;
  private hovering = false;
  private liftTime = 0;
  private activePointer: number | null = null;
  private lastTouchTime = 0;
  private filmLevel = 0;
  private drawnTip: Vec2 | null = null;
  private impulse = 0;
  private lastFrame = 0;
  private lastActivity = 0;
  private readonly start = now();
  private disposed = false;

  /** Turns a pointer event into the bowl's uv (0…1 across its square). */
  locate: (e: PointerEvent) => Vec2 = () => [0.5, 0.5];
  /** Called when the bowl wants frames again. */
  onWake: (() => void) | null = null;

  constructor(
    private gl: GL,
    private brush: BrushState,
    /** The bowl of clear water rather than ink. */
    readonly water = false,
  ) {
    const p = (fs: string) => new Program(gl, FULLSCREEN_VS, fs);
    this.programs = {
      advect: p(S.ADVECT_FS),
      divergence: p(S.DIVERGENCE_FS),
      jacobi: p(S.JACOBI_FS),
      project: p(S.PROJECT_FS),
      dye: p(S.DYE_FS),
      film: p(S.FILM_FS),
      wave: p(S.WAVE_FS),
      render: p(S.RENDER_FS),
    };
    this.vao = gl.createVertexArray()!;
    const f = formats(gl);
    const t = (fmt = f.rg16f, size = GRID) => new Target(gl, size, size, fmt);
    this.vel = [t(), t()];
    this.prs = [t(f.r16f), t(f.r16f)];
    this.dye = [t(f.rgba16f), t(f.rgba16f)];
    this.wave = [t(), t()];
    this.dvg = t(f.r16f);
    this.film = [t(f.r16f, FILM_GRID), t(f.r16f, FILM_GRID)];
    for (const x of [...this.vel, ...this.prs, ...this.dye, ...this.wave, ...this.film, this.dvg]) x.clear();
    this.wake();
  }

  dispose() {
    this.disposed = true;
    for (const x of [...this.vel, ...this.prs, ...this.dye, ...this.wave, ...this.film, this.dvg]) x.dispose();
  }

  /** True while the ink is still moving or the brush is over the bowl. */
  get active() {
    return !this.disposed && now() - this.lastActivity < 6;
  }

  wake() {
    this.lastActivity = now();
    this.onWake?.();
  }

  // MARK: Brush tracking

  private radius(uv: Vec2) {
    return len(uv[0] * 2 - 1, uv[1] * 2 - 1);
  }

  private uvOf(e: PointerEvent): Vec2 {
    return this.locate(e);
  }

  private track(e: PointerEvent, began: boolean) {
    const uv = this.uvOf(e);
    const isPen = e.pointerType === 'pen';
    if (isPen) {
      const tilt = penTilt(e);
      if (tilt.azimuth) this.direction = tilt.azimuth;
      this.foreshorten = Math.max(0.45, Math.cos(tilt.altitude));
      this.press += (Math.min(1, e.pressure * 1.8) - this.press) * 0.4;
    } else {
      this.press += (0.55 - this.press) * 0.3;
    }
    const wasInPool = this.radius(this.tipUV) < POOL_RADIUS;
    const time = e.timeStamp / 1000;
    if (began) {
      this.velocity = [0, 0];
      if (this.radius(uv) < POOL_RADIUS) this.impulse -= 0.35 + 0.5 * this.press;
    } else {
      const dt = Math.max(1 / 480, time - this.lastTouchTime);
      const dx = uv[0] - this.tipUV[0], dy = uv[1] - this.tipUV[1];
      this.velocity = [this.velocity[0] + (dx / dt - this.velocity[0]) * 0.4, this.velocity[1] + (dy / dt - this.velocity[1]) * 0.4];
      const r = this.radius(uv);
      if (!this.water && r >= POOL_RADIUS && r < OUTER_RADIUS) {
        // 逼墨: drawing the tuft over the wall presses ink out of it.
        const removed = this.brush.scrape(len(dx, dy), this.press);
        const level = 0.1 + 0.3 * this.brush.load + Math.min(1.1, removed * 45);
        this.filmLevel = Math.max(this.filmLevel, level * (0.6 + 0.6 * this.press));
      } else if (r < POOL_RADIUS && !wasInPool) {
        this.impulse -= 0.2;
      }
    }
    this.lastTouchTime = time;
    this.tipUV = uv;
    this.height = 0;
    this.tuftVisible = true;
    this.touching = true;
    this.wake();
  }

  onDown = (e: PointerEvent) => {
    if (this.activePointer !== null) return;
    this.activePointer = e.pointerId;
    this.track(e, true);
  };

  onMove = (e: PointerEvent) => {
    if (this.activePointer === e.pointerId) {
      const events = e.getCoalescedEvents?.() ?? [];
      for (const c of events.length ? events : [e]) this.track(c, false);
      return;
    }
    if (this.activePointer !== null) return;
    // Hovering: a mouse or a hovering pen shows the brush over the stone.
    this.tipUV = this.uvOf(e);
    this.height = e.pointerType === 'pen' ? 0.15 : 0.3;
    if (e.pointerType === 'pen') {
      const tilt = penTilt(e);
      if (tilt.azimuth) this.direction = tilt.azimuth;
      this.foreshorten = Math.max(0.45, Math.cos(tilt.altitude));
    }
    this.tuftVisible = true;
    this.hovering = true;
    this.wake();
  };

  onUp = (e: PointerEvent) => {
    if (this.activePointer !== e.pointerId) return;
    this.activePointer = null;
    this.touching = false;
    if (this.radius(this.tipUV) < POOL_RADIUS) this.impulse += 0.25;
    this.height = 0.2;
    this.liftTime = now();
    this.press = 0;
    this.wake();
  };

  onLeave = (e: PointerEvent) => {
    if (this.activePointer === e.pointerId) return;
    this.hovering = false;
    this.tuftVisible = false;
    this.wake();
  };

  // MARK: Simulation & drawing

  private run(program: Program, target: Target, textures: [string, Target][]) {
    const gl = this.gl;
    gl.bindFramebuffer(gl.FRAMEBUFFER, target.fbo);
    gl.viewport(0, 0, target.width, target.height);
    program.use();
    this.setUniforms(program);
    textures.forEach(([name, t], i) => program.tex(name, i, t.tex));
    drawFullscreen(gl);
  }

  private u: Record<string, number[]> = {};

  private setUniforms(p: Program) {
    for (const [k, v] of Object.entries(this.u)) p.f4(k, v);
  }

  /** 1 with gold ink (泥金) in the pool: metal to look at, and thicker to stir. */
  private get gold() {
    return !this.water && this.brush.poolMetal > 0 ? 1 : 0;
  }

  /** Moves the ink on by one frame. */
  step() {
    if (this.disposed) return;
    const gl = this.gl;
    const t = now();
    const dt = this.lastFrame > 0 ? Math.min(0.05, t - this.lastFrame) : 1 / 60;
    this.lastFrame = t;

    // Once lifted, the brush leaves the picture unless the pointer keeps hovering.
    if (this.tuftVisible && !this.touching && !this.hovering && t - this.liftTime > 1.2) this.tuftVisible = false;
    const inPool = this.touching && this.radius(this.tipUV) < POOL_RADIUS;
    let releasing = false;
    const speed = len(this.velocity[0], this.velocity[1]);
    if (inPool) {
      if (this.water) releasing = this.brush.rinse(dt, Math.min(1, speed * 1.2));
      else this.brush.dip(dt, this.press);
    }

    const kind = this.brush.kind;
    const rootRadius = Math.max(0.012, (this.brush.maxWidthCM * 0.42) / DIAMETER_CM);
    const tuftLength = (kind.tuftCM / DIAMETER_CM) * this.foreshorten;
    const onWall = this.touching && !inPool && this.radius(this.tipUV) < OUTER_RADIUS;
    const from = onWall ? this.drawnTip ?? this.tipUV : this.tipUV;
    const handle = kind.handle;
    const pool = this.water ? [...this.brush.waterMurk, 1] : [...this.brush.poolPigment, 0];
    this.u = {
      uBrush: [this.tipUV[0], this.tipUV[1], this.velocity[0], this.velocity[1]],
      uBrushB: [inPool ? 1 : 0, this.press, rootRadius * 1.6 + 0.035, dt],
      uFilm: [onWall ? this.filmLevel : 0, this.height, this.tuftVisible ? 1 : 0, t - this.start],
      uPrev: [from[0], from[1], onWall ? 1 : 0, 1 / FILM_GRID],
      uTuft: [this.direction[0], this.direction[1], tuftLength, rootRadius],
      uBrushInk: [handle.r, handle.g, handle.b, this.impulse - (inPool ? 0.03 * Math.min(speed, 2) : 0)],
      uPoolInk: pool,
      uWash: [...this.brush.pigment, releasing ? 1 : 0],
      uPx: [1, 1, 1 / GRID, 1 / GRID],
      uOrigin: [0, 0, this.gold, 0],
    };
    this.drawnTip = onWall ? [...this.tipUV] : null;
    this.filmLevel = 0;
    this.impulse = 0;

    gl.bindVertexArray(this.vao);
    gl.disable(gl.BLEND);
    gl.disable(gl.SCISSOR_TEST);
    const P = this.programs;
    const swap = (a: Target[]) => a.reverse();
    this.run(P.advect, this.vel[1], [['uVel', this.vel[0]]]);
    swap(this.vel);
    this.run(P.divergence, this.dvg, [['uVel', this.vel[0]]]);
    for (let i = 0; i < 14; i++) {
      this.run(P.jacobi, this.prs[1], [['uPrs', this.prs[0]], ['uDvg', this.dvg]]);
      swap(this.prs);
    }
    this.run(P.project, this.vel[1], [['uVel', this.vel[0]], ['uPrs', this.prs[0]]]);
    swap(this.vel);
    this.run(P.dye, this.dye[1], [['uDye', this.dye[0]], ['uVel', this.vel[0]]]);
    swap(this.dye);
    this.run(P.film, this.film[1], [['uFilmT', this.film[0]]]);
    swap(this.film);
    this.run(P.wave, this.wave[1], [['uWave', this.wave[0]]]);
    swap(this.wave);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);

    // A resting brush stops dragging the ink.
    this.velocity = [this.velocity[0] * 0.82, this.velocity[1] * 0.82];
    if (this.touching || this.tuftVisible) this.lastActivity = t;
  }

  /**
   * Draws the bowl into the default framebuffer (`viewW`×`viewH`) as the square at `x`, `y`
   * (device px, y down), `size` across, blended over what is there.
   */
  draw(x: number, y: number, size: number, viewW: number, viewH: number) {
    if (this.disposed || !this.u.uPx) return;
    const gl = this.gl;
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.viewport(0, 0, viewW, viewH);
    gl.bindVertexArray(this.vao);
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    this.u.uPx = [size, size, 1 / GRID, 1 / GRID];
    this.u.uOrigin = [x, viewH - y - size, this.gold, 0];
    const P = this.programs;
    P.render.use();
    this.setUniforms(P.render);
    P.render.tex('uDye', 0, this.dye[0].tex).tex('uWave', 1, this.wave[0].tex).tex('uPrs', 2, this.prs[0].tex).tex('uFilmT', 3, this.film[0].tex);
    drawFullscreen(gl);
    gl.disable(gl.BLEND);
  }
}

/** Altitude above the surface and the direction the pen leans towards, from a pointer event. */
export function penTilt(e: PointerEvent): { altitude: number; azimuth: Vec2 | null } {
  const ev = e as PointerEvent & { altitudeAngle?: number; azimuthAngle?: number };
  if (typeof ev.altitudeAngle === 'number' && typeof ev.azimuthAngle === 'number') {
    const upright = ev.altitudeAngle >= Math.PI / 2 - 0.02;
    return { altitude: ev.altitudeAngle, azimuth: upright ? null : [Math.cos(ev.azimuthAngle), Math.sin(ev.azimuthAngle)] };
  }
  const tx = Math.tan(((e.tiltX || 0) * Math.PI) / 180), ty = Math.tan(((e.tiltY || 0) * Math.PI) / 180);
  const l = Math.hypot(tx, ty);
  if (l < 1e-3) return { altitude: Math.PI / 2, azimuth: null };
  return { altitude: Math.atan(1 / l), azimuth: [tx / l, ty / l] };
}
