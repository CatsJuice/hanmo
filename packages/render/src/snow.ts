// WebGL2 port of apps/ios/Hanmo/Ink/SnowLayer.swift and Shaders/Snow.metal. 特效：雪. Flakes fall
// down the sheet and settle on the upper edges of whatever is written there, piling up into
// drifts that lap a little way over the ink. The snow is a layer of its own, drawn over the
// finished picture: the sheet's ink never knows about it.
//
// The sheet is divided into a coarse grid, a few cells to the depth of the deepest drift. `ink`
// says which cells are written on (read back from the sheet when it changes), `snow` how deep the
// snow lies on each cell that is the top of a stroke, and `mask` is the picture of all that snow
// which the shader smooths, cuts out and lights. Only the handful of cells a flake lands on are
// repainted and sent to the GPU.
import { formats, FULLSCREEN_VS, NOISE_GLSL, Program, Target, drawFullscreen, type GL } from './gl';
import type { Box, PaperRenderer } from './paper';

const HEAD = /* glsl */ `#version 300 es
precision highp float;
precision highp sampler2D;
${NOISE_GLSL}
float saturate(float x) { return clamp(x, 0.0, 1.0); }
`;

/** The snow lying on the strokes: see `snow_cap_frag`. */
const CAP_FS = HEAD + /* glsl */ `
uniform sampler2D uMask;
uniform vec4 uRect;   // the sheet in target px (y down): origin, size
uniform vec4 uView;   // target size, opacity, 0
uniform vec4 uGrid;   // grid size, sheet size in sheet px
out vec4 outColor;
void main() {
  vec2 fp = vec2(gl_FragCoord.x, uView.y - gl_FragCoord.y);
  vec2 uv = (fp - uRect.xy) / uRect.zw;
  if (any(lessThan(uv, vec2(0.0))) || any(greaterThan(uv, vec2(1.0)))) { outColor = vec4(0.0); return; }
  vec2 cell = 1.0 / uGrid.xy;
  vec2 d = cell;
  float m00 = texture(uMask, uv + vec2(-d.x, -d.y)).r;
  float m10 = texture(uMask, uv + vec2(d.x, -d.y)).r;
  float m01 = texture(uMask, uv + vec2(-d.x, d.y)).r;
  float m11 = texture(uMask, uv + vec2(d.x, d.y)).r;
  // The shadow falls down and to the right, a little way off.
  vec2 off = vec2(0.9, 1.5) * cell;
  float ms = 0.5 * (texture(uMask, uv - off).r + texture(uMask, uv - off * 0.55).r);
  float m = 0.25 * (m00 + m10 + m01 + m11);
  vec2 g = uv * uGrid.xy;
  // A ragged edge: packed snow does not end in a clean line.
  float edge = m + 0.11 * (vnoise(g * 0.8) - 0.5) + 0.05 * (vnoise(g * 2.6) - 0.5);
  // Compute derivative before the data-dependent early exit so quad lanes stay defined.
  float w = max(fwidth(edge) * 0.8, 0.02);
  if (m <= 0.001 && ms <= 0.001) { outColor = vec4(0.0); return; }
  float a = smoothstep(0.5 - w, 0.5 + w, edge);

  vec2 slope = vec2(m10 + m11 - m00 - m01, m01 + m11 - m00 - m10);
  vec3 n = normalize(vec3(-slope, 0.55));
  float lit = saturate(dot(n, normalize(vec3(-0.45, -0.65, 0.62))));
  // Blue-grey where it turns away from the light, white where it faces it.
  vec3 col = mix(vec3(0.76, 0.82, 0.92), vec3(1.0), smoothstep(0.18, 0.66, lit));
  // Deep in the drift it is a touch brighter than at its thin rim.
  col *= 0.94 + 0.06 * smoothstep(0.5, 1.0, m);
  col *= 0.975 + 0.025 * hash21(floor(fp));

  float shadow = 0.34 * smoothstep(0.25, 0.85, ms) * (1.0 - a);
  outColor = vec4(col * a, a + shadow) * uView.z;
}`;

/** A flake in the air, or a lump of snow knocked off a stroke: see `snow_speck_vert`. */
const SPECK_VS = /* glsl */ `#version 300 es
precision highp float;
layout(location = 0) in vec4 aA;   // sheet x, y, radius (sheet px), opacity
layout(location = 1) in vec4 aB;   // softness, seed, defocus, 0
layout(location = 2) in vec2 aCorner;
uniform vec4 uRect;
uniform vec4 uView;
uniform vec4 uGrid;
out vec2 vQ;
flat out float vAlpha;
flat out float vSoft;
flat out float vSeed;
flat out float vDefocus;
void main() {
  vec2 corner = aCorner * 2.0 - 1.0;
  float k = uRect.z / uGrid.z;
  // Never thinner than the screen can show.
  float r = max(aA.z * k, 0.9) + 1.0;
  vec2 p = uRect.xy + aA.xy * k + corner * r;
  gl_Position = vec4(p.x / uView.x * 2.0 - 1.0, 1.0 - p.y / uView.y * 2.0, 0.0, 1.0);
  vQ = corner * r / (r - 1.0);
  vAlpha = aA.w * uView.z;
  vSoft = aB.x;
  vSeed = aB.y;
  vDefocus = aB.z;
}`;

const SPECK_FS = /* glsl */ `#version 300 es
precision highp float;
in vec2 vQ;
flat in float vAlpha;
flat in float vSoft;
flat in float vSeed;
flat in float vDefocus;
out vec4 outColor;
void main() {
  float len = length(vQ);
  if (len >= 1.0) discard;
  // Not quite round, while it is sharp enough to tell.
  if (vSoft < 0.9) len *= 1.0 + 0.12 * sin(atan(vQ.y, vQ.x) * 3.0 + vSeed * 6.283) * (1.0 - vSoft);
  float a = (1.0 - smoothstep(1.0 - vSoft, 1.0, len)) * vAlpha;
  // Shaded underneath, so that it shows against white paper too.
  vec3 col = mix(vec3(1.0), vec3(0.76, 0.83, 0.94), clamp(vQ.y * 0.55 + vQ.x * 0.25 + 0.2, 0.0, 1.0));
  if (vDefocus > 0.0) {
    // Out of focus, close to the lens: no edge and no shading left, only a soft haze of light
    // that thins out from the middle.
    float haze = (exp(-4.0 * len * len) - 0.0183) / 0.9817;
    a = mix(a, haze * vAlpha, vDefocus);
    col = mix(col, vec3(0.97, 0.98, 1.0), vDefocus);
  }
  outColor = vec4(col * a, a);
}`;

/** A cell with this much ink over it holds snow up. */
const SOLID = 90;
/** The most cells a grid has: fewer than on an iPad, since the grid is gone over in script. */
const MAX_CELLS = 600_000;
const MAX_SPECKS = 2048;

interface Flake {
  x: number;
  y: number;
  radius: number;
  fall: number;
  phase: number;
  swing: number;
  reach: number;
  alpha: number;
  seed: number;
  /** Over ink or snow it could not settle on: it falls on past. */
  passing: boolean;
}

/**
 * A flake between the lens and the sheet, out of focus: the sheet is what is in focus, so the
 * nearer one comes the bigger, softer and fainter it is, and the faster it crosses the view. They
 * never reach the sheet. Measured in view units (the short side of the view), from its top left,
 * so they stay with the screen while the sheet is slid or zoomed under them.
 */
interface Drift {
  u: number;
  v: number;
  /** 0 at the sheet, 1 at the lens. */
  z: number;
  radius: number;
  fall: number;
  phase: number;
  swing: number;
  reach: number;
  alpha: number;
  soft: number;
  defocus: number;
  seed: number;
}

/** Snow knocked off a stroke, on its way off the sheet. */
interface Clump {
  x: number;
  y: number;
  vx: number;
  vy: number;
  radius: number;
  /** Seconds before it lets go. */
  wait: number;
  seed: number;
}

const rand = (lo: number, hi: number) => lo + Math.random() * (hi - lo);

/** The snow lying on one sheet at one size: the grid, what is written under it, and its mask. */
class SnowGrid {
  readonly cols: number;
  readonly rows: number;
  /** Sheet pixels to a cell. */
  readonly cellW: number;
  readonly cellH: number;
  /** The deepest the snow lies, in cells. */
  readonly depth: number;
  ink: Uint8Array;
  private snow: Float32Array;
  mask: Uint8Array;
  hasSnow = false;
  /** Cells of the mask drawn again and not yet sent to the GPU. */
  dirty: Box[] = [];
  private shedding: { x: number; y: number; first: number; sum: number; top: number } | null = null;
  /** Lumps that have come off, for the layer to let fall. */
  fallen: Clump[] = [];

  constructor(readonly sheetW: number, readonly sheetH: number, depthPx: number) {
    // Eight cells to the deepest drift, or fewer on a sheet that would need too many.
    let cell = depthPx / 8;
    const wanted = (sheetW / cell) * (sheetH / cell);
    if (wanted > MAX_CELLS) cell *= Math.sqrt(wanted / MAX_CELLS);
    this.cols = Math.max(8, Math.round(sheetW / cell));
    this.rows = Math.max(8, Math.round(sheetH / cell));
    this.cellW = sheetW / this.cols;
    this.cellH = sheetH / this.rows;
    this.depth = depthPx / this.cellH;
    const n = this.cols * this.rows;
    this.ink = new Uint8Array(n);
    this.snow = new Float32Array(n);
    this.mask = new Uint8Array(n);
  }

  /** Takes the whole sheet's ink (RGBA, a cell to a pixel) and heaps the drifts `settled` full on it. */
  fillIn(cover: Uint8Array, settled: number) {
    const { cols, rows, ink } = this;
    for (let i = 0, n = cols * rows; i < n; i++) ink[i] = cover[i * 4];
    if (settled > 0) {
      for (let y = 0; y < rows; y++) {
        for (let x = 0; x < cols; x++) {
          if (!this.isLedge(x, y)) continue;
          const h = this.room(x, y) * settled;
          if (h > 0) {
            this.snow[y * cols + x] = h;
            this.hasSnow = true;
          }
        }
      }
      if (this.hasSnow) this.repaint(0, 0, cols, rows);
    }
    this.dirty = [{ x0: 0, y0: 0, x1: cols, y1: rows }];
  }

  /** How full the drifts are, taken all together, 0…1. */
  fill(): number {
    if (!this.hasSnow) return 0;
    const { cols, rows } = this;
    let lying = 0, most = 0;
    for (let y = 0; y < rows; y++) {
      for (let x = 0; x < cols; x++) {
        if (!this.isLedge(x, y)) continue;
        lying += this.snow[y * cols + x];
        most += this.room(x, y);
      }
    }
    return most > 0 ? Math.min(1, lying / most) : 0;
  }

  isLedge(x: number, y: number) {
    const { ink, cols } = this;
    return ink[y * cols + x] >= SOLID && (y === 0 || ink[(y - 1) * cols + x] < SOLID);
  }

  /** The top of a stroke in column `x`, at `y` or within `reach` cells of it; -1 if there is none. */
  private ledge(y: number, x: number, reach: number): number {
    const { cols, rows } = this;
    if (x < 0 || x >= cols) return -1;
    if (y >= 0 && y < rows && this.isLedge(x, y)) return y;
    for (let d = 1; d <= reach; d++) {
      if (y - d >= 0 && y - d < rows && this.isLedge(x, y - d)) return y - d;
      if (y + d >= 0 && y + d < rows && this.isLedge(x, y + d)) return y + d;
    }
    return -1;
  }

  private lattice(i: number, j: number) {
    let n = (Math.imul(i, 374761393) + Math.imul(j, 668265263)) >>> 0;
    n = Math.imul(n ^ (n >>> 13), 1274126177) >>> 0;
    return ((n ^ (n >>> 16)) & 0xffff) / 65535;
  }

  /** A slow wave over the sheet, 0…1: drifts are deeper in some places than in others. */
  private swell(x: number, y: number) {
    const k = 1 / (this.depth * 1.7);
    const fx = x * k, fy = y * k;
    const ix = Math.floor(fx), iy = Math.floor(fy);
    let tx = fx - ix, ty = fy - iy;
    tx = tx * tx * (3 - 2 * tx);
    ty = ty * ty * (3 - 2 * ty);
    const a = this.lattice(ix, iy), b = this.lattice(ix + 1, iy), c = this.lattice(ix, iy + 1), d = this.lattice(ix + 1, iy + 1);
    const top = a + (b - a) * tx;
    return top + (c + (d - c) * tx - top) * ty;
  }

  /** How many cells of ink lie in a row through (x, y), counted no further than `far`. */
  private across(x: number, y: number, far: number) {
    const { ink, cols, rows } = this;
    if (y >= rows) return far;
    const row = y * cols;
    let n = 1, l = x - 1, r = x + 1;
    while (n < far && l >= 0 && ink[row + l] >= SOLID) (n += 1), (l -= 1);
    while (n < far && r < cols && ink[row + r] >= SOLID) (n += 1), (r += 1);
    return n;
  }

  /** How thick the stroke is under the ledge at (x, y), in cells: the lesser of how far it runs
   *  down from there and how far across, half way down. */
  private girth(x: number, y: number) {
    const { ink, cols, rows } = this;
    const far = Math.floor(this.depth / 0.68) + 2;
    let down = 1;
    while (down < far && y + down < rows && ink[(y + down) * cols + x] >= SOLID) down += 1;
    // Deep enough: it is as thick as it is wide.
    if (down >= far) return Math.min(far, this.across(x, y + (far >> 1), far));
    return Math.min(down, this.across(x, y + (down >> 1), far));
  }

  /** How deep the snow can lie on the ledge at (x, y), in cells: the full depth on a level top,
   *  less the steeper the edge runs and towards the end of a stroke. */
  private room(x: number, y: number) {
    const steep = (dx: number) => {
      const other = this.ledge(y, x + dx, 7);
      return other < 0 ? 3 : Math.abs(other - y) / 2;
    };
    const flat = Math.min(1, 1 - (0.26 * (steep(-2) + steep(2))) / 2);
    // Nothing stays on an edge that is all but upright.
    if (flat < 0.3) return 0;
    // A thin stroke carries a thin drift: about two thirds of its own width, so that heavy snow
    // does not bury fine writing.
    return Math.min(this.depth * flat * (0.66 + 0.5 * this.swell(x, y)), Math.max(1.3, 0.68 * this.girth(x, y)));
  }

  /** Lays `amount` cells of snow on the ledge at (x, y) and, thinning out, on the ledges beside
   *  it. False when the ledge is full. */
  settle(x: number, y: number, amount: number, spread: number): boolean {
    const { cols, snow } = this;
    const most = this.room(x, y);
    if (!(most > 0) || snow[y * cols + x] >= most * 0.97) return false;
    let lowest = y, highest = y;
    for (const side of [-1, 1]) {
      let at = y;
      for (let step = side === -1 ? 0 : 1; step <= spread; step++) {
        const xx = x + side * step;
        const yy = this.ledge(at, xx, 2);
        if (yy < 0) break;
        at = yy;
        const t = step / (spread + 1);
        const j = yy * cols + xx;
        const full = this.room(xx, yy);
        if (snow[j] < full) snow[j] = Math.min(full, snow[j] + amount * (0.5 + 0.5 * Math.cos(t * Math.PI)));
        lowest = Math.max(lowest, yy);
        highest = Math.min(highest, yy);
      }
    }
    this.hasSnow = true;
    this.repaint(x - spread - 2, highest - Math.floor(this.depth) - 3, x + spread + 3, lowest + 5);
    return true;
  }

  /** Draws the snow inside the box (cells) into the mask again. */
  private repaint(bx0: number, by0: number, bx1: number, by1: number) {
    const { cols, rows, snow, mask, depth } = this;
    const x0 = Math.max(0, bx0), y0 = Math.max(0, by0), x1 = Math.min(cols, bx1), y1 = Math.min(rows, by1);
    if (x1 <= x0 || y1 <= y0) return;
    const lap = 0.3 * depth;
    // Ledges outside the box whose snow reaches into it.
    const from = Math.max(0, y0 - Math.floor(lap) - 3), to = Math.min(rows, y1 + Math.floor(depth * 1.2) + 4);
    for (let x = x0; x < x1; x++) {
      for (let y = y0; y < y1; y++) mask[y * cols + x] = 0;
      for (let y = from; y < to; y++) {
        const h = snow[y * cols + x];
        if (!(h > 0)) continue;
        // From the top of the drift down to a little way over the ink. Both run with their
        // neighbours': a stroke's edge climbs a cell at a time, the snow on it does not.
        let top = (y - h) * 2, base = y * 2, weight = 2;
        let left = y, right = y;
        for (let d = 1; d <= 2; d++) {
          const k = d === 1 ? 1.5 : 0.75;
          let yy = this.ledge(left, x - d, 2);
          if (yy >= 0 && snow[yy * cols + x - d] > 0) {
            left = yy;
            top += (yy - snow[yy * cols + x - d]) * k;
            base += yy * k;
            weight += k;
          }
          yy = this.ledge(right, x + d, 2);
          if (yy >= 0 && snow[yy * cols + x + d] > 0) {
            right = yy;
            top += (yy - snow[yy * cols + x + d]) * k;
            base += yy * k;
            weight += k;
          }
        }
        top /= weight;
        const bottom = Math.max(base / weight, y) + Math.min(0.3 * h + 0.2, lap);
        const a = Math.max(y0, Math.floor(top)), b = Math.min(y1, Math.ceil(bottom));
        for (let c = a; c < b; c++) {
          const covered = Math.min(bottom, c + 1) - Math.max(top, c);
          const value = Math.max(0, Math.min(255, Math.floor(covered * 255)));
          if (value > mask[c * cols + x]) mask[c * cols + x] = value;
        }
      }
    }
    this.dirty.push({ x0, y0, x1, y1 });
  }

  /**
   * Takes the ink's cover inside `box` (cells; `cover` is RGBA, the box's rows only) as just
   * drawn, and deals with the snow whose stroke is no longer under it: rubbed out, taken back, or
   * written over. Only the cells that went from ink to paper or back are gone over.
   */
  read(box: Box, cover: Uint8Array) {
    const { cols, rows, ink, snow } = this;
    const w = box.x1 - box.x0, h = box.y1 - box.y0;
    let x0 = Infinity, x1 = -1, y0 = Infinity, bottom = -1;
    for (let r = 0; r < h; r++) {
      const o = (box.y0 + r) * cols + box.x0, n = r * w * 4;
      let first = -1, last = -1;
      for (let c = 0; c < w; c++) {
        const now = cover[n + c * 4], was = ink[o + c];
        if (now === was) continue;
        if (now >= SOLID !== was >= SOLID) {
          if (first < 0) first = c;
          last = c;
        }
        ink[o + c] = now;
      }
      if (first < 0) continue;
      x0 = Math.min(x0, box.x0 + first);
      x1 = Math.max(x1, box.x0 + last + 1);
      y0 = Math.min(y0, box.y0 + r);
      bottom = box.y0 + r + 1;
    }
    if (bottom <= y0 || !this.hasSnow) return;
    // A cell is a ledge by the cell above it, so the row under the change may have changed too.
    const y1 = Math.min(rows, bottom + 1);
    let lost = false;
    for (let x = x0; x < x1; x++) {
      for (let y = y0; y < y1; y++) {
        const i = y * cols + x;
        const height = snow[i];
        if (!(height > 0) || this.isLedge(x, y)) continue;
        snow[i] = 0;
        lost = true;
        // Wet ink creeps: an edge that moved by a cell or two keeps its snow.
        let kept = false;
        for (const dy of [-1, 1, -2, 2]) {
          if (y + dy < 0 || y + dy >= rows) continue;
          const j = (y + dy) * cols + x;
          if (this.isLedge(x, y + dy) && snow[j] === 0) {
            snow[j] = height;
            kept = true;
            break;
          }
        }
        if (!kept) this.shed(x, y, height);
      }
    }
    this.dropShed();
    if (lost) this.repaint(x0 - 2, y0 - Math.floor(this.depth * 1.2) - 3, x1 + 2, y1 + Math.floor(0.3 * this.depth) + 3);
  }

  /** The snow on (x, y) has nothing under it any more: it goes into a lump with its neighbours'
   *  and falls. */
  private shed(x: number, y: number, height: number) {
    const s = this.shedding;
    if (s && x - s.x <= 1 && Math.abs(y - s.y) <= 3 && x - s.first < 3) {
      this.shedding = { x, y, first: s.first, sum: s.sum + height, top: Math.min(s.top, y - height) };
    } else {
      this.dropShed();
      this.shedding = { x, y, first: x, sum: height, top: y - height };
    }
  }

  private dropShed() {
    const s = this.shedding;
    if (!s) return;
    this.shedding = null;
    const radius = Math.max(1.1, Math.min(this.depth * 0.9, Math.sqrt(s.sum / Math.PI) * 1.5));
    this.fallen.push({
      x: ((s.first + s.x) / 2 + 0.5) * this.cellW,
      y: ((s.top + s.y) / 2) * this.cellH,
      vx: rand(-0.035, 0.035) * Math.min(this.sheetW, this.sheetH),
      vy: 0,
      radius: radius * this.cellW * rand(0.8, 1.1),
      wait: rand(0, 0.18),
      seed: Math.random(),
    });
  }
}

/** A reading of the ink on its way back from the GPU. */
interface Reading {
  grid: SnowGrid;
  box: Box;
  buffer: WebGLBuffer;
  sync: WebGLSync | null;
  /** The first look at a new grid: how full its drifts are to start. */
  settled: number | null;
}

export class SnowLayer {
  private capP: Program;
  private speckP: Program;
  private emptyVAO: WebGLVertexArrayObject;
  private speckVAO: WebGLVertexArrayObject;
  private speckBuffer: WebGLBuffer;
  private cornerBuffer: WebGLBuffer;
  private specks = new Float32Array(MAX_SPECKS * 8);
  private maskTex: WebGLTexture | null = null;
  private coverTarget: Target | null = null;

  /** Snowing, or stopped and melting away. */
  on = true;
  private opacity = 0;
  private sheetW = 0;
  private sheetH = 0;
  /** The deepest the snow lies, in sheet pixels. */
  private depthPx = 0;
  /** The snow as it lies, once the sheet's ink has first been read. */
  private grid: SnowGrid | null = null;
  /** A sheet was laid out and has no grid yet: how full its drifts are to start. */
  private awaiting: number | null = null;
  private reading: Reading | null = null;
  private lastSense = 0;
  /** Sheet pixels whose ink may have changed since it was last read. */
  private inkDirty: Box | null = null;
  /** The ink changed while a new grid was being laid out. */
  private stale = false;

  private flakes: Flake[] = [];
  /** Nearest last, so that they are drawn over the ones behind them. */
  private drifts: Drift[] = [];
  /** The whole view, in sheet px, as of the last step: where the drifts are drawn. */
  private view: Box = { x0: 0, y0: 0, x1: 0, y1: 0 };
  private clumps: Clump[] = [];
  private needsFlakes = true;
  /** Fine snow too small to see falling, owed to the sheet. */
  private dust = 0;
  /** Where the snow lying on the sheet has changed since `takeChanged` (sheet px). */
  private changed: Box[] = [];

  /** `size` 0…1: how big the flakes are and how deep the snow can lie. */
  constructor(private gl: GL, private renderer: PaperRenderer, readonly size: number) {
    this.capP = new Program(gl, FULLSCREEN_VS, CAP_FS);
    this.speckP = new Program(gl, SPECK_VS, SPECK_FS);
    this.emptyVAO = gl.createVertexArray()!;
    this.speckVAO = gl.createVertexArray()!;
    this.speckBuffer = gl.createBuffer()!;
    this.cornerBuffer = gl.createBuffer()!;
    gl.bindVertexArray(this.speckVAO);
    gl.bindBuffer(gl.ARRAY_BUFFER, this.speckBuffer);
    gl.bufferData(gl.ARRAY_BUFFER, this.specks.byteLength, gl.DYNAMIC_DRAW);
    for (let i = 0; i < 2; i++) {
      gl.enableVertexAttribArray(i);
      gl.vertexAttribPointer(i, 4, gl.FLOAT, false, 32, i * 16);
      gl.vertexAttribDivisor(i, 1);
    }
    // Some implementations refuse to draw when every attribute is per instance.
    gl.bindBuffer(gl.ARRAY_BUFFER, this.cornerBuffer);
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([0, 0, 1, 0, 0, 1, 1, 1]), gl.STATIC_DRAW);
    gl.enableVertexAttribArray(2);
    gl.vertexAttribPointer(2, 2, gl.FLOAT, false, 0, 0);
    gl.bindVertexArray(null);
    gl.bindBuffer(gl.ARRAY_BUFFER, null);
  }

  /** Still to be drawn: snowing, or not yet melted. */
  get isLive() {
    return this.on || this.opacity > 0;
  }

  /** Snow lies on the sheet and can be drawn. */
  get hasSnow() {
    return !!this.grid?.hasSnow;
  }

  dispose() {
    const gl = this.gl;
    this.dropReading();
    this.dropGrid();
    if (this.pbo) {
      gl.deleteBuffer(this.pbo);
      this.pbo = null;
    }
    this.pboCap = 0;
    this.coverScratch = null;
    gl.deleteBuffer(this.speckBuffer);
    gl.deleteBuffer(this.cornerBuffer);
    gl.deleteVertexArray(this.speckVAO);
    gl.deleteVertexArray(this.emptyVAO);
  }

  private pbo: WebGLBuffer | null = null;
  private pboCap = 0;
  private coverScratch: Uint8Array | null = null;

  private dropReading() {
    const r = this.reading;
    if (!r) return;
    if (r.sync) this.gl.deleteSync(r.sync);
    this.reading = null;
  }

  private dropGrid() {
    if (this.maskTex) this.gl.deleteTexture(this.maskTex);
    this.coverTarget?.dispose();
    this.maskTex = null;
    this.coverTarget = null;
    this.grid = null;
  }

  // MARK: Laying out

  /** A sheet of `width` by `height` sheet pixels. `settled` 0…1 is how full its drifts are to
   *  begin with: none on a fresh sheet, as they were left on one that was put away. */
  layOut(width: number, height: number, settled = 0) {
    this.sheetW = width;
    this.sheetH = height;
    this.dropReading();
    this.dropGrid();
    this.inkDirty = null;
    this.awaiting = Math.max(0, Math.min(1, settled));
    this.flakes = [];
    this.drifts = [];
    this.clumps = [];
    this.needsFlakes = true;
    this.dust = 0;
    this.depthPx = Math.min(width, height) * (0.005 + 0.023 * this.size);
  }

  /** How full the drifts are, taken all together, 0…1. */
  get fill(): number {
    // Laid out and not yet read: as full as it is about to be made.
    if (!this.grid) return this.awaiting ?? this.reading?.settled ?? 0;
    return this.grid.fill();
  }

  /** The ink inside `box` (sheet pixels) may have changed; nothing for the whole sheet. */
  inkChanged(box?: Box) {
    if (this.sheetW <= 0) return;
    if (!this.grid) {
      this.stale = true;
      return;
    }
    const b = box ?? { x0: 0, y0: 0, x1: this.sheetW, y1: this.sheetH };
    const old = this.inkDirty;
    this.inkDirty = old ? { x0: Math.min(old.x0, b.x0), y0: Math.min(old.y0, b.y0), x1: Math.max(old.x1, b.x1), y1: Math.max(old.y1, b.y1) } : { ...b };
  }

  // MARK: Reading the ink

  /** Has the sheet's ink drawn into the grid's cover inside `box` (cells) and asks for it back,
   *  without holding the page up: it is fetched on a later frame, once the GPU has got that far. */
  private sense(grid: SnowGrid, box: Box, settled: number | null) {
    const gl = this.gl;
    const target = this.coverTarget;
    if (!target || gl.isContextLost()) return;
    this.renderer.inkCover(target, box);
    const bytes = (box.x1 - box.x0) * (box.y1 - box.y0) * 4;
    if (bytes <= 0) return;
    gl.bindFramebuffer(gl.FRAMEBUFFER, target.fbo);
    if (!this.pbo) this.pbo = gl.createBuffer()!;
    gl.bindBuffer(gl.PIXEL_PACK_BUFFER, this.pbo);
    if (bytes > this.pboCap) {
      gl.bufferData(gl.PIXEL_PACK_BUFFER, bytes, gl.STREAM_READ);
      this.pboCap = bytes;
    }
    gl.readPixels(box.x0, box.y0, box.x1 - box.x0, box.y1 - box.y0, gl.RGBA, gl.UNSIGNED_BYTE, 0);
    gl.bindBuffer(gl.PIXEL_PACK_BUFFER, null);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    const sync = gl.fenceSync(gl.SYNC_GPU_COMMANDS_COMPLETE, 0);
    gl.flush();
    this.reading = { grid, box, buffer: this.pbo, sync, settled };
  }

  /** Takes a reading that has come back. */
  private collect() {
    const gl = this.gl;
    const r = this.reading;
    if (!r) return;
    if (gl.isContextLost()) {
      this.reading = null;
      return;
    }
    if (r.sync) {
      const status = gl.clientWaitSync(r.sync, 0, 0);
      if (status === gl.TIMEOUT_EXPIRED) return;
      if (status === gl.WAIT_FAILED) {
        this.dropReading();
        return;
      }
      gl.deleteSync(r.sync);
    }
    this.reading = null;
    const { box, grid } = r;
    const bytes = (box.x1 - box.x0) * (box.y1 - box.y0) * 4;
    if (!this.coverScratch || this.coverScratch.length < bytes) {
      this.coverScratch = new Uint8Array(bytes);
    }
    const cover = this.coverScratch.subarray(0, bytes);
    gl.bindBuffer(gl.PIXEL_PACK_BUFFER, r.buffer);
    gl.getBufferSubData(gl.PIXEL_PACK_BUFFER, 0, cover);
    gl.bindBuffer(gl.PIXEL_PACK_BUFFER, null);
    if (r.settled !== null) {
      grid.fillIn(cover, r.settled);
      this.grid = grid;
      // Whatever was written or rubbed out meanwhile is looked at again.
      this.inkDirty = this.stale ? { x0: 0, y0: 0, x1: this.sheetW, y1: this.sheetH } : null;
      this.stale = false;
    } else if (grid === this.grid) {
      grid.read(box, cover);
      if (grid.fallen.length) {
        this.clumps.push(...grid.fallen.slice(0, Math.max(0, 900 - this.clumps.length)));
        grid.fallen = [];
      }
    }
  }

  /** Sends the cells of the mask that were drawn again to the GPU. */
  private flush() {
    const gl = this.gl;
    const grid = this.grid;
    if (!grid || !grid.dirty.length || !this.maskTex) return;
    let boxes = grid.dirty;
    grid.dirty = [];
    if (boxes.length > 24) {
      const all = { ...boxes[0] };
      for (const b of boxes) {
        all.x0 = Math.min(all.x0, b.x0);
        all.y0 = Math.min(all.y0, b.y0);
        all.x1 = Math.max(all.x1, b.x1);
        all.y1 = Math.max(all.y1, b.y1);
      }
      boxes = [all];
    }
    gl.bindTexture(gl.TEXTURE_2D, this.maskTex);
    gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
    gl.pixelStorei(gl.UNPACK_ROW_LENGTH, grid.cols);
    for (const b of boxes) {
      // The shader smooths the mask and throws its shadow a few cells further.
      this.changed.push({ x0: (b.x0 - 3) * grid.cellW, y0: (b.y0 - 3) * grid.cellH, x1: (b.x1 + 3) * grid.cellW, y1: (b.y1 + 3) * grid.cellH });
      gl.pixelStorei(gl.UNPACK_SKIP_PIXELS, b.x0);
      gl.pixelStorei(gl.UNPACK_SKIP_ROWS, b.y0);
      gl.texSubImage2D(gl.TEXTURE_2D, 0, b.x0, b.y0, b.x1 - b.x0, b.y1 - b.y0, gl.RED, gl.UNSIGNED_BYTE, grid.mask);
    }
    gl.pixelStorei(gl.UNPACK_SKIP_PIXELS, 0);
    gl.pixelStorei(gl.UNPACK_SKIP_ROWS, 0);
    gl.pixelStorei(gl.UNPACK_ROW_LENGTH, 0);
    gl.pixelStorei(gl.UNPACK_ALIGNMENT, 4);
  }

  /** Where the snow lying on the sheet has changed since this was last asked (sheet px): whoever
   *  keeps a picture of it draws those parts again. */
  takeChanged(): Box[] {
    const out = this.changed;
    this.changed = [];
    return out;
  }

  // MARK: Each frame

  private newFlake(lo: [number, number], hi: [number, number], anywhere: boolean): Flake {
    const short = Math.min(this.sheetW, this.sheetH);
    const big = Math.random();
    const radius = this.depthPx * (0.17 + 0.23 * big * big);
    const span = hi[1] - lo[1];
    return {
      x: rand(lo[0] - 0.06 * short, hi[0] + 0.06 * short),
      y: anywhere ? rand(lo[1] - span, lo[1]) : lo[1] - radius - rand(0, 0.05 * span),
      radius,
      fall: short * (0.075 + 0.085 * big + 0.03 * Math.random()) * (0.85 + 0.5 * this.size),
      phase: rand(0, 2 * Math.PI),
      swing: rand(0.6, 1.8),
      reach: short * rand(0.006, 0.03),
      alpha: 0.78 + 0.22 * big,
      seed: Math.random(),
      passing: false,
    };
  }

  /** A flake out of focus, at depth `z`, somewhere in a view `w` by `h` view units. */
  private newDrift(z: number, w: number, h: number, anywhere: boolean): Drift {
    const near = z * z;
    const radius = (0.004 + 0.014 * z + 0.11 * near * z) * (0.75 + 0.5 * this.size) * rand(0.8, 1.2);
    // Blurred the more the further it is from the sheet it is focused on.
    const defocus = Math.min(1, Math.max(0, (z - 0.12) / 0.7));
    // Seen from closer, the same fall crosses more of the view: one by the lens is gone in a blink.
    const pace = 1 / (1 - 0.9 * z);
    return {
      u: rand(-0.1, w + 0.1),
      v: anywhere ? rand(-radius, h) : -radius - rand(0, 0.15 * h),
      z,
      radius,
      fall: (0.11 + 0.05 * Math.random()) * pace * (0.85 + 0.5 * this.size),
      phase: rand(0, 2 * Math.PI),
      swing: rand(0.5, 1.5),
      reach: rand(0.008, 0.03) * pace,
      // A big blur spreads the same light thin.
      alpha: (0.9 / (1 + 4.5 * defocus * defocus)) * rand(0.85, 1),
      soft: 0.6 + 0.4 * defocus,
      defocus,
      seed: Math.random(),
    };
  }

  /** Moves the flakes out of focus on by `step` seconds, in a view `w` by `h` view units. */
  private drift(step: number, now: number, w: number, h: number) {
    const drifts = this.drifts;
    if (this.on && !drifts.length) {
      const wanted = Math.round(42 - 14 * this.size);
      // Most of them far back, a few close to the lens.
      for (let i = 0; i < wanted; i++) drifts.push(this.newDrift(0.14 + 0.86 * Math.pow(Math.random(), 1.35), w, h, true));
      drifts.sort((a, b) => a.z - b.z);
    }
    const wind = 0.02 * Math.sin(now * 0.23);
    let i = 0;
    while (i < drifts.length) {
      const f = drifts[i];
      f.phase += f.swing * step;
      f.u += (wind / (1 - 0.9 * f.z) + f.reach * Math.sin(f.phase)) * step;
      f.v += f.fall * step;
      if (f.v - f.radius > h || f.u < -0.3 || f.u > w + 0.3) {
        if (!this.on) {
          drifts.splice(i, 1);
          continue;
        }
        // Back in at the top, as near as it was: the order they are drawn in holds.
        drifts[i] = this.newDrift(f.z, w, h, false);
      }
      i += 1;
    }
  }

  /**
   * Moves the snow on by `dt` seconds. `visible` is the part of the sheet's plane on screen, in
   * sheet pixels (it runs past the sheet where the desk shows): flakes fall through all of it.
   * `view` is the whole view, in sheet pixels, which flakes out of focus fall through; the
   * visible part when not given. Reads the ink again when it has changed.
   */
  advance(dt: number, now: number, visible: Box, view: Box = visible) {
    if (this.sheetW <= 0 || this.sheetH <= 0) return;
    const gl = this.gl;
    const step = Math.min(dt, 0.05);
    this.collect();
    if (!this.reading && this.awaiting !== null && this.renderer.width > 0) {
      // The first look at the sheet: a grid is laid out, and filled once its ink is back.
      const settled = this.awaiting;
      this.awaiting = null;
      const made = new SnowGrid(this.sheetW, this.sheetH, this.depthPx);
      const fmt = formats(gl);
      this.coverTarget = new Target(gl, made.cols, made.rows, fmt.rgba8);
      this.maskTex = gl.createTexture()!;
      gl.bindTexture(gl.TEXTURE_2D, this.maskTex);
      gl.texStorage2D(gl.TEXTURE_2D, 1, gl.R8, made.cols, made.rows);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
      this.stale = false;
      this.sense(made, { x0: 0, y0: 0, x1: made.cols, y1: made.rows }, settled);
      this.lastSense = now;
    }
    this.opacity = Math.max(0, Math.min(1, this.opacity + (step / (this.on ? 0.4 : 0.7)) * (this.on ? 1 : -1)));

    const g = this.grid;
    const dirty = this.inkDirty;
    if (g && dirty && !this.reading && now - this.lastSense > 0.08) {
      const box = {
        x0: Math.max(0, Math.floor(dirty.x0 / g.cellW) - 1),
        y0: Math.max(0, Math.floor(dirty.y0 / g.cellH) - 1),
        x1: Math.min(g.cols, Math.ceil(dirty.x1 / g.cellW) + 1),
        y1: Math.min(g.rows, Math.ceil(dirty.y1 / g.cellH) + 1),
      };
      this.inkDirty = null;
      if (box.x1 > box.x0 && box.y1 > box.y0) {
        this.sense(g, box, null);
        this.lastSense = now;
      }
    }

    const lo: [number, number] = [visible.x0, visible.y0], hi: [number, number] = [visible.x1, visible.y1];
    if (hi[0] <= lo[0] || hi[1] <= lo[1]) return;
    const short = Math.min(this.sheetW, this.sheetH);
    const flakes = this.flakes;

    this.view = { ...view };
    const unit = Math.min(view.x1 - view.x0, view.y1 - view.y0);
    if (unit > 0) this.drift(step, now, (view.x1 - view.x0) / unit, (view.y1 - view.y0) / unit);

    if (this.on) {
      const wanted = Math.floor(240 - 110 * this.size);
      if (this.needsFlakes) {
        this.needsFlakes = false;
        flakes.length = 0;
        for (let i = 0; i < wanted; i++) flakes.push(this.newFlake(lo, hi, true));
      }
      while (flakes.length < wanted) flakes.push(this.newFlake(lo, hi, false));
      if (flakes.length > wanted) flakes.length = wanted;

      // The fine snow nobody sees falling: it finds a ledge straight down from somewhere on the
      // sheet, so a stroke under open paper gathers more than one under another. Past the bottom
      // it comes round to the top again: none of it is lost while a ledge in its column has room.
      if (g) {
        this.dust += step * g.cols * 0.3;
        while (this.dust >= 1) {
          this.dust -= 1;
          const x = Math.floor(Math.random() * g.cols);
          let y = Math.floor(Math.random() * g.rows);
          for (let n = 0; n < g.rows; n++) {
            if (g.isLedge(x, y) && g.settle(x, y, g.depth * 0.075, 3)) break;
            y = y + 1 === g.rows ? 0 : y + 1;
          }
        }
      }
    }

    const wind = short * 0.018 * Math.sin(now * 0.23);
    let i = 0;
    while (i < flakes.length) {
      const f = flakes[i];
      f.phase += f.swing * step;
      f.x += (wind + f.reach * Math.sin(f.phase)) * step;
      f.y += f.fall * step;
      let gone = f.y - f.radius > hi[1];
      // The sheet was slid or zoomed from under it.
      const astray = f.x < lo[0] - 0.2 * short || f.x > hi[0] + 0.2 * short || f.y < lo[1] - 1.3 * (hi[1] - lo[1]);
      if (!gone && this.on && g) {
        const cx = Math.floor(f.x / g.cellW), cy = Math.floor(f.y / g.cellH);
        if (cx >= 0 && cx < g.cols && cy >= 0 && cy < g.rows) {
          const c = cy * g.cols + cx;
          const onInk = g.ink[c] >= SOLID;
          if (onInk || g.mask[c] > 128) {
            if (!f.passing) {
              // Up to the top of the stroke it fell into, or down through the snow to the stroke
              // that holds it.
              let y = cy;
              let tries = Math.floor(g.depth) + 4;
              if (onInk) {
                while (y > 0 && g.ink[(y - 1) * g.cols + cx] >= SOLID && tries > 0) (y -= 1), (tries -= 1);
              } else {
                while (y < g.rows - 1 && g.ink[y * g.cols + cx] < SOLID && tries > 0) (y += 1), (tries -= 1);
              }
              if (g.isLedge(cx, y) && g.settle(cx, y, g.depth * 0.12, Math.max(2, Math.floor((f.radius / g.cellW) * 1.6 + 0.5)))) gone = true;
              else f.passing = true;
            }
          } else {
            f.passing = false;
          }
        }
      }
      if (gone || astray) {
        if (this.on) {
          const fresh = this.newFlake(lo, hi, false);
          // One that strayed comes back anywhere, not in a row along the top.
          if (astray && !gone) fresh.y = rand(lo[1], hi[1]);
          flakes[i] = fresh;
          i += 1;
        } else {
          flakes.splice(i, 1);
        }
      } else {
        i += 1;
      }
    }

    if (this.clumps.length) {
      const gravity = 2.6 * short;
      const floor = Math.max(hi[1], this.sheetH);
      this.clumps = this.clumps.filter((c) => {
        if (c.wait > 0) {
          c.wait -= step;
          return true;
        }
        c.vy += gravity * step;
        c.x += c.vx * step;
        c.y += c.vy * step;
        return c.y - c.radius <= floor;
      });
    }
    this.flush();
  }

  private uniforms(p: Program, rect: ArrayLike<number>, viewW: number, viewH: number, opacity: number) {
    p.f4('uRect', rect)
      .f4('uView', [viewW, viewH, opacity, 0])
      .f4('uGrid', [this.grid?.cols ?? 1, this.grid?.rows ?? 1, this.sheetW, this.sheetH]);
  }

  private drawCaps(rect: ArrayLike<number>, viewW: number, viewH: number, opacity: number) {
    const gl = this.gl;
    if (!this.grid?.hasSnow || !this.maskTex) return;
    gl.bindVertexArray(this.emptyVAO);
    this.capP.use().tex('uMask', 0, this.maskTex);
    this.uniforms(this.capP, rect, viewW, viewH, opacity);
    drawFullscreen(gl);
  }

  /**
   * Draws the snow lying on the strokes over the picture already in the bound framebuffer, whose
   * size is `viewW` by `viewH`; `rect` is where the sheet lies in it, in its pixels with y running
   * down. It changes only where `takeChanged` says, so it can be kept with the picture under it.
   * The caller sets the scissor.
   */
  drawLying(rect: ArrayLike<number>, viewW: number, viewH: number, opacity = 1) {
    const gl = this.gl;
    if (!this.grid?.hasSnow || opacity <= 0) return;
    gl.viewport(0, 0, viewW, viewH);
    // Premultiplied, like the picture under it.
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    this.drawCaps(rect, viewW, viewH, opacity);
    gl.bindVertexArray(null);
    gl.disable(gl.BLEND);
  }

  /** How much of the snow shows, 0…1: it comes and goes over a moment. */
  get shown() {
    return this.opacity;
  }

  /** Flakes are in the air, or lumps on their way down: `drawFalling` has something to draw. */
  get falling() {
    return this.opacity > 0 && this.flakes.length + this.drifts.length + this.clumps.length > 0;
  }

  /**
   * Draws what is in the air (flakes, and lumps knocked off a stroke) over the picture already in
   * the bound framebuffer; `rect` as for `drawLying`. This is all of the snow that moves from one
   * frame to the next. The caller sets the scissor.
   */
  drawFalling(rect: ArrayLike<number>, viewW: number, viewH: number) {
    const gl = this.gl;
    if (this.sheetW <= 0 || this.opacity <= 0) return;
    const count = Math.min(MAX_SPECKS, this.flakes.length + this.drifts.length + this.clumps.length);
    if (count === 0) return;
    gl.viewport(0, 0, viewW, viewH);
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    {
      const s = this.specks;
      let n = 0;
      for (const c of this.clumps) {
        if (n >= count) break;
        const o = n * 8;
        s[o] = c.x;
        s[o + 1] = c.y;
        s[o + 2] = c.radius;
        s[o + 3] = 1;
        s[o + 4] = 0.3;
        s[o + 5] = c.seed;
        s[o + 6] = 0;
        n += 1;
      }
      for (const f of this.flakes) {
        if (n >= count) break;
        const o = n * 8;
        s[o] = f.x;
        s[o + 1] = f.y;
        s[o + 2] = f.radius;
        s[o + 3] = f.alpha;
        s[o + 4] = 0.45;
        s[o + 5] = f.seed;
        s[o + 6] = 0;
        n += 1;
      }
      // Out of focus, in front of the sheet: drawn last, the nearest over the rest.
      const v = this.view;
      const unit = Math.min(v.x1 - v.x0, v.y1 - v.y0);
      for (const f of this.drifts) {
        if (n >= count) break;
        const o = n * 8;
        s[o] = v.x0 + f.u * unit;
        s[o + 1] = v.y0 + f.v * unit;
        s[o + 2] = f.radius * unit;
        s[o + 3] = f.alpha;
        s[o + 4] = f.soft;
        s[o + 5] = f.seed;
        s[o + 6] = f.defocus;
        n += 1;
      }
      gl.bindVertexArray(this.speckVAO);
      gl.bindBuffer(gl.ARRAY_BUFFER, this.speckBuffer);
      gl.bufferSubData(gl.ARRAY_BUFFER, 0, s, 0, n * 8);
      this.speckP.use();
      this.uniforms(this.speckP, rect, viewW, viewH, this.opacity);
      gl.drawArraysInstanced(gl.TRIANGLE_STRIP, 0, 4, n);
      gl.bindBuffer(gl.ARRAY_BUFFER, null);
    }
    gl.bindVertexArray(null);
    gl.disable(gl.BLEND);
  }

  /** The snow lying on the sheet, over a picture of the whole sheet `w` by `h` in the bound
   *  framebuffer. Flakes in the air are left out. */
  drawStill(w: number, h: number) {
    this.gl.disable(this.gl.SCISSOR_TEST);
    this.drawLying([0, 0, w, h], w, h);
  }
}
