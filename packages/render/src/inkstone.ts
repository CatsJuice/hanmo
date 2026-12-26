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
  private flowUntil = 0;
  private dyeUntil = 0;
  private poolDye = 0;
  private rippleUntil = 0;
  private filmUntil = 0;
  private dirty = true;
  private steppedOnce = false;
  private lastWaterMurk: Vec2 | [number, number, number];
  private readonly start = now();
  private disposed = false;

  private readonly uBrush = new Float32Array(4);
  private readonly uBrushB = new Float32Array(4);
  private readonly uFilm = new Float32Array(4);
  private readonly uPrev = new Float32Array(4);
  private readonly uTuft = new Float32Array(4);
  private readonly uBrushInk = new Float32Array(4);
  private readonly uPoolInk = new Float32Array(4);
  private readonly uWash = new Float32Array(4);
  private readonly uPx = new Float32Array([1, 1, 1 / GRID, 1 / GRID]);
  private readonly uOrigin = new Float32Array(4);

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
    this.lastWaterMurk = brush.waterMurk;
    for (const x of [...this.vel, ...this.prs, ...this.dye, ...this.wave, ...this.film, this.dvg]) x.clear();
  }

  dispose() {
    if (this.disposed) return;
    this.disposed = true;
    for (const x of [...this.vel, ...this.prs, ...this.dye, ...this.wave, ...this.film, this.dvg]) x.dispose();
    this.gl.deleteVertexArray(this.vao);
  }

  /** Clears stirred flow, dye streaks and surface ripples (e.g. when replacing water). */
  clearLiquid() {
    if (this.disposed) return;
    for (const x of [...this.vel, ...this.prs, ...this.dye, ...this.wave, this.dvg]) x.clear();
    this.flowUntil = 0;
    this.dyeUntil = 0;
    this.poolDye = 0;
    this.rippleUntil = 0;
    this.velocity[0] = 0;
    this.velocity[1] = 0;
    this.impulse = 0;
    this.lastWaterMurk = this.brush.waterMurk;
    this.dirty = true;
  }

  /** True while the liquid is still settling, a lifted brush is fading out, or uniforms need refresh. */
  get active() {
    if (this.disposed) return false;
    const t = now();
    return (
      this.dirty ||
      this.touching ||
      (this.tuftVisible && !this.hovering) ||
      t < this.flowUntil ||
      (this.poolDye > 0 && t < this.dyeUntil) ||
      t < this.rippleUntil ||
      t < this.filmUntil
    );
  }

  wake() {
    if (this.water && this.brush.waterMurk !== this.lastWaterMurk) {
      this.lastWaterMurk = this.brush.waterMurk;
      if (this.brush.waterMurk[0] === 0 && this.brush.waterMurk[1] === 0 && this.brush.waterMurk[2] === 0) {
        this.clearLiquid();
      }
    }
    this.dirty = true;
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

  private setUniforms(p: Program) {
    p.f4('uBrush', this.uBrush)
      .f4('uBrushB', this.uBrushB)
      .f4('uFilm', this.uFilm)
      .f4('uPrev', this.uPrev)
      .f4('uTuft', this.uTuft)
      .f4('uBrushInk', this.uBrushInk)
      .f4('uPoolInk', this.uPoolInk)
      .f4('uWash', this.uWash)
      .f4('uPx', this.uPx)
      .f4('uOrigin', this.uOrigin);
  }

  private run(program: Program, target: Target, t0Name: string, t0: Target, t1Name?: string, t1?: Target) {
    const gl = this.gl;
    gl.bindFramebuffer(gl.FRAMEBUFFER, target.fbo);
    gl.viewport(0, 0, target.width, target.height);
    program.use();
    this.setUniforms(program);
    program.tex(t0Name, 0, t0.tex);
    if (t1Name && t1) program.tex(t1Name, 1, t1.tex);
    drawFullscreen(gl);
  }

  private swap(pair: Target[]) {
    const tmp = pair[0];
    pair[0] = pair[1];
    pair[1] = tmp;
  }

  /** 1 with gold ink (泥金) in the pool: metal to look at, and thicker to stir. */
  private get gold() {
    return !this.water && this.brush.poolMetal > 0 ? 1 : 0;
  }

  /** Moves the ink on by one frame. */
  step() {
    if (this.disposed) return;
    this.dirty = false;
    this.steppedOnce = true;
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
    const pool = this.water ? this.brush.waterMurk : this.brush.poolPigment;
    const rippleImpulse = this.impulse - (inPool ? 0.03 * Math.min(speed, 2) : 0);

    this.uBrush[0] = this.tipUV[0];
    this.uBrush[1] = this.tipUV[1];
    this.uBrush[2] = this.velocity[0];
    this.uBrush[3] = this.velocity[1];

    this.uBrushB[0] = inPool ? 1 : 0;
    this.uBrushB[1] = this.press;
    this.uBrushB[2] = rootRadius * 1.6 + 0.035;
    this.uBrushB[3] = dt;

    this.uFilm[0] = onWall ? this.filmLevel : 0;
    this.uFilm[1] = this.height;
    this.uFilm[2] = this.tuftVisible ? 1 : 0;
    this.uFilm[3] = t - this.start;

    this.uPrev[0] = from[0];
    this.uPrev[1] = from[1];
    this.uPrev[2] = onWall ? 1 : 0;
    this.uPrev[3] = 1 / FILM_GRID;

    this.uTuft[0] = this.direction[0];
    this.uTuft[1] = this.direction[1];
    this.uTuft[2] = tuftLength;
    this.uTuft[3] = rootRadius;

    this.uBrushInk[0] = handle.r;
    this.uBrushInk[1] = handle.g;
    this.uBrushInk[2] = handle.b;
    this.uBrushInk[3] = rippleImpulse;

    this.uPoolInk[0] = pool[0];
    this.uPoolInk[1] = pool[1];
    this.uPoolInk[2] = pool[2];
    this.uPoolInk[3] = this.water ? 1 : 0;

    this.uWash[0] = this.brush.pigment[0];
    this.uWash[1] = this.brush.pigment[1];
    this.uWash[2] = this.brush.pigment[2];
    this.uWash[3] = releasing ? 1 : 0;

    this.uPx[0] = 1;
    this.uPx[1] = 1;
    this.uPx[2] = 1 / GRID;
    this.uPx[3] = 1 / GRID;

    this.uOrigin[0] = 0;
    this.uOrigin[1] = 0;
    this.uOrigin[2] = this.gold;
    this.uOrigin[3] = 0;

    const injectingDye = inPool && (this.water ? releasing : speed > 1e-4);
    if (inPool && speed > 1e-4) this.flowUntil = t + 6;
    if (injectingDye) {
      this.poolDye = 1;
      this.dyeUntil = t + 6;
    }
    if (rippleImpulse !== 0) this.rippleUntil = t + 5;
    if (onWall && this.filmLevel > 0.001) this.filmUntil = t + 6;

    this.drawnTip = onWall ? [this.tipUV[0], this.tipUV[1]] : null;
    this.filmLevel = 0;
    this.impulse = 0;

    const runFlow = t < this.flowUntil;
    const runDye = this.poolDye > 0 && (t < this.dyeUntil || runFlow);
    const runFilm = t < this.filmUntil;
    const runWave = t < this.rippleUntil;

    if (runFlow || runDye || runFilm || runWave) {
      gl.bindVertexArray(this.vao);
      gl.disable(gl.BLEND);
      gl.disable(gl.SCISSOR_TEST);
      const P = this.programs;
      if (runFlow) {
        this.run(P.advect, this.vel[1], 'uVel', this.vel[0]);
        this.swap(this.vel);
        gl.bindFramebuffer(gl.FRAMEBUFFER, this.dvg.fbo);
        gl.viewport(0, 0, GRID, GRID);
        P.divergence.use().f4('uPx', this.uPx).tex('uVel', 0, this.vel[0].tex);
        drawFullscreen(gl);

        P.jacobi.use().f4('uPx', this.uPx).tex('uDvg', 1, this.dvg.tex);
        for (let i = 0; i < 14; i++) {
          gl.bindFramebuffer(gl.FRAMEBUFFER, this.prs[1].fbo);
          P.jacobi.tex('uPrs', 0, this.prs[0].tex);
          drawFullscreen(gl);
          this.swap(this.prs);
        }

        gl.bindFramebuffer(gl.FRAMEBUFFER, this.vel[1].fbo);
        P.project.use().f4('uPx', this.uPx).tex('uVel', 0, this.vel[0].tex).tex('uPrs', 1, this.prs[0].tex);
        drawFullscreen(gl);
        this.swap(this.vel);
      }
      if (runDye) {
        this.run(P.dye, this.dye[1], 'uDye', this.dye[0], 'uVel', this.vel[0]);
        this.swap(this.dye);
        if (!injectingDye) {
          this.poolDye *= Math.max(0, 1 - (this.gold ? 0.12 : 0.35) * dt);
          if (this.poolDye < 0.003) {
            this.dye[0].clear();
            this.dye[1].clear();
            this.poolDye = 0;
            this.dyeUntil = 0;
          }
        }
      }
      if (runFilm) {
        this.run(P.film, this.film[1], 'uFilmT', this.film[0]);
        this.swap(this.film);
      }
      if (runWave) {
        this.run(P.wave, this.wave[1], 'uWave', this.wave[0]);
        this.swap(this.wave);
      }
      gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    }

    // A resting brush stops dragging the ink.
    this.velocity[0] *= 0.82;
    this.velocity[1] *= 0.82;
    if (Math.hypot(this.velocity[0], this.velocity[1]) < 1e-5) {
      this.velocity[0] = 0;
      this.velocity[1] = 0;
    }
  }

  /**
   * Draws the bowl into the default framebuffer (`viewW`×`viewH`) as the square at `x`, `y`
   * (device px, y down), `size` across, blended over what is there.
   */
  draw(x: number, y: number, size: number, viewW: number, viewH: number) {
    if (this.disposed || !this.steppedOnce || size <= 0) return;
    const glY = viewH - y - size;
    const vx0 = Math.max(0, Math.floor(x)), vy0 = Math.max(0, Math.floor(glY));
    const vx1 = Math.min(viewW, Math.ceil(x + size)), vy1 = Math.min(viewH, Math.ceil(glY + size));
    if (vx1 <= vx0 || vy1 <= vy0) return;
    const gl = this.gl;
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.viewport(vx0, vy0, vx1 - vx0, vy1 - vy0);
    gl.bindVertexArray(this.vao);
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    this.uPx[0] = size;
    this.uPx[1] = size;
    this.uPx[2] = 1 / GRID;
    this.uPx[3] = 1 / GRID;
    this.uOrigin[0] = x;
    this.uOrigin[1] = glY;
    this.uOrigin[2] = this.gold;
    this.uOrigin[3] = 0;
    const P = this.programs;
    P.render.use();
    this.setUniforms(P.render);
    P.render.tex('uDye', 0, this.dye[0].tex).tex('uWave', 1, this.wave[0].tex).tex('uPrs', 2, this.prs[0].tex).tex('uFilmT', 3, this.film[0].tex);
    drawFullscreen(gl);
    gl.viewport(0, 0, viewW, viewH);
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
