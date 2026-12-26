// Small WebGL2 helpers shared by the renderers.
//
// Texture convention: a texel's row index is its y in "sheet" / "view" space, which runs
// downwards. Off-screen passes therefore never flip; only passes that draw into a canvas turn
// gl_FragCoord.y around (see `VIEW_Y` in the shaders).

export type GL = WebGL2RenderingContext;

export const FULLSCREEN_VS = /* glsl */ `#version 300 es
precision highp float;
out vec2 vUV;
void main() {
  vec2 p = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2));
  vUV = p;
  gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
}`;

/** Hash and value noise, identical to the Metal versions so patterns match the iOS app. */
export const NOISE_GLSL = /* glsl */ `
float hash21(vec2 p) {
  vec3 p3 = fract(vec3(p.xyx) * 0.1031);
  p3 += dot(p3, p3.yzx + 33.33);
  return fract((p3.x + p3.y) * p3.z);
}
float vnoise(vec2 p) {
  vec2 i = floor(p), f = fract(p);
  vec2 u = f * f * (3.0 - 2.0 * f);
  return mix(mix(hash21(i), hash21(i + vec2(1, 0)), u.x),
             mix(hash21(i + vec2(0, 1)), hash21(i + vec2(1, 1)), u.x), u.y);
}
`;

export function createContext(canvas: HTMLCanvasElement | OffscreenCanvas, opts: WebGLContextAttributes = {}): GL {
  const gl = canvas.getContext('webgl2', {
    alpha: true,
    antialias: false,
    depth: false,
    stencil: false,
    premultipliedAlpha: true,
    ...opts,
  }) as GL | null;
  if (!gl) throw new Error('WebGL2 is not available');
  if (!gl.getExtension('EXT_color_buffer_float')) throw new Error('EXT_color_buffer_float is not available');
  return gl;
}

function shader(gl: GL, type: number, src: string): WebGLShader {
  const s = gl.createShader(type)!;
  gl.shaderSource(s, src);
  gl.compileShader(s);
  return s;
}

interface Linked {
  program: WebGLProgram;
  uniforms: Map<string, WebGLUniformLocation | null>;
}

// Programs are kept for as long as their context: a sheet or a bowl made again (every time the
// desk opens) finds its shaders already built. Whoever uses a program sets every uniform it reads.
const linked = new WeakMap<GL, Map<string, Linked>>();

const maxTexSizes = new WeakMap<GL, number>();

export function maxTextureSize(gl: GL): number {
  let m = maxTexSizes.get(gl);
  if (!m) {
    m = (gl.getParameter(gl.MAX_TEXTURE_SIZE) as number) || 4096;
    maxTexSizes.set(gl, m);
  }
  return m;
}

function link(gl: GL, vs: string, fs: string): Linked {
  let known = linked.get(gl);
  if (!known) linked.set(gl, (known = new Map()));
  const key = `${vs}\u0000${fs}`;
  const had = known.get(key);
  if (had && !gl.isContextLost() && gl.isProgram(had.program)) return had;
  const p = gl.createProgram()!;
  const parts: [WebGLShader, string][] = [
    [shader(gl, gl.VERTEX_SHADER, vs), vs],
    [shader(gl, gl.FRAGMENT_SHADER, fs), fs],
  ];
  for (const [s] of parts) gl.attachShader(p, s);
  gl.linkProgram(p);
  // One question for the whole program: every answer makes the page wait for the GPU process
  // (most of all in Safari), so the shaders are asked only when the link has failed.
  if (!gl.isContextLost() && !gl.getProgramParameter(p, gl.LINK_STATUS)) {
    let errMsg = `Program link failed: ${gl.getProgramInfoLog(p)}`;
    for (const [s, src] of parts) {
      if (gl.getShaderParameter(s, gl.COMPILE_STATUS)) continue;
      const numbered = src.split('\n').map((l, i) => `${i + 1}: ${l}`).join('\n');
      errMsg = `Shader compile failed: ${gl.getShaderInfoLog(s)}\n${numbered}`;
      break;
    }
    for (const [s] of parts) gl.deleteShader(s);
    gl.deleteProgram(p);
    throw new Error(errMsg);
  }
  for (const [s] of parts) gl.deleteShader(s);
  const made = { program: p, uniforms: new Map<string, WebGLUniformLocation | null>() };
  known.set(key, made);
  return made;
}

export class Program {
  readonly program: WebGLProgram;
  private uniforms: Map<string, WebGLUniformLocation | null>;

  constructor(readonly gl: GL, vs: string, fs: string) {
    const made = link(gl, vs, fs);
    this.program = made.program;
    this.uniforms = made.uniforms;
  }

  use() {
    this.gl.useProgram(this.program);
    return this;
  }

  loc(name: string) {
    if (!this.uniforms.has(name)) this.uniforms.set(name, this.gl.getUniformLocation(this.program, name));
    return this.uniforms.get(name)!;
  }

  i1(name: string, v: number) {
    this.gl.uniform1i(this.loc(name), v);
    return this;
  }
  f1(name: string, v: number) {
    this.gl.uniform1f(this.loc(name), v);
    return this;
  }
  f2(name: string, x: number, y: number) {
    this.gl.uniform2f(this.loc(name), x, y);
    return this;
  }
  f3(name: string, x: number, y: number, z: number) {
    this.gl.uniform3f(this.loc(name), x, y, z);
    return this;
  }
  f4(name: string, v: ArrayLike<number>) {
    this.gl.uniform4f(this.loc(name), v[0], v[1], v[2], v[3]);
    return this;
  }
  /** Binds `tex` to texture unit `unit` and points the sampler uniform at it. */
  tex(name: string, unit: number, tex: WebGLTexture) {
    const gl = this.gl;
    gl.activeTexture(gl.TEXTURE0 + unit);
    gl.bindTexture(gl.TEXTURE_2D, tex);
    gl.uniform1i(this.loc(name), unit);
    return this;
  }
}

export interface Format {
  internal: number;
  format: number;
  type: number;
  bytes: number;
}

export const formats = (gl: GL) => ({
  rgba16f: { internal: gl.RGBA16F, format: gl.RGBA, type: gl.HALF_FLOAT, bytes: 8 } as Format,
  rg16f: { internal: gl.RG16F, format: gl.RG, type: gl.HALF_FLOAT, bytes: 4 } as Format,
  r16f: { internal: gl.R16F, format: gl.RED, type: gl.HALF_FLOAT, bytes: 2 } as Format,
  rgba8: { internal: gl.RGBA8, format: gl.RGBA, type: gl.UNSIGNED_BYTE, bytes: 4 } as Format,
  r8: { internal: gl.R8, format: gl.RED, type: gl.UNSIGNED_BYTE, bytes: 1 } as Format,
});

const renderable = new WeakMap<GL, Set<number>>();

export class Target {
  readonly tex: WebGLTexture;
  readonly fbo: WebGLFramebuffer;
  readonly width: number;
  readonly height: number;

  constructor(readonly gl: GL, width: number, height: number, readonly fmt: Format) {
    const max = maxTextureSize(gl);
    this.width = Math.max(1, Math.min(max, Math.round(width)));
    this.height = Math.max(1, Math.min(max, Math.round(height)));
    this.tex = gl.createTexture()!;
    gl.bindTexture(gl.TEXTURE_2D, this.tex);
    gl.texStorage2D(gl.TEXTURE_2D, 1, fmt.internal, this.width, this.height);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    this.fbo = gl.createFramebuffer()!;
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.fbo);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, this.tex, 0);
    // Asked once for each format: the answer makes the page wait for the GPU process, and targets
    // are made in the middle of writing (every stroke keeps a piece of the sheet for undo).
    let ok = renderable.get(gl);
    if (!ok) renderable.set(gl, (ok = new Set()));
    if (!ok.has(fmt.internal) && !gl.isContextLost()) {
      const status = gl.checkFramebufferStatus(gl.FRAMEBUFFER);
      if (status !== gl.FRAMEBUFFER_COMPLETE) throw new Error(`Framebuffer incomplete: 0x${status.toString(16)}`);
      ok.add(fmt.internal);
    }
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
  }

  get bytes() {
    return this.width * this.height * this.fmt.bytes;
  }

  clear() {
    const gl = this.gl;
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.fbo);
    gl.disable(gl.SCISSOR_TEST);
    gl.clearColor(0, 0, 0, 0);
    gl.clear(gl.COLOR_BUFFER_BIT);
  }

  dispose() {
    this.gl.deleteFramebuffer(this.fbo);
    this.gl.deleteTexture(this.tex);
  }
}

/** Two targets drawn to at once (multiple render targets). */
export class Pair {
  readonly fbo: WebGLFramebuffer;

  constructor(readonly gl: GL, readonly a: Target, readonly b: Target) {
    this.fbo = gl.createFramebuffer()!;
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.fbo);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, a.tex, 0);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT1, gl.TEXTURE_2D, b.tex, 0);
    gl.drawBuffers([gl.COLOR_ATTACHMENT0, gl.COLOR_ATTACHMENT1]);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
  }

  bind() {
    const gl = this.gl;
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.fbo);
    gl.viewport(0, 0, this.a.width, this.a.height);
  }

  dispose() {
    this.gl.deleteFramebuffer(this.fbo);
  }
}

/** Copies a rectangle of `src` into `dst` (same format), like a Metal blit. */
export function copyRect(gl: GL, src: Target, sx: number, sy: number, w: number, h: number, dst: Target, dx: number, dy: number) {
  if (w <= 0 || h <= 0) return;
  gl.disable(gl.SCISSOR_TEST);
  gl.bindFramebuffer(gl.READ_FRAMEBUFFER, src.fbo);
  gl.bindFramebuffer(gl.DRAW_FRAMEBUFFER, dst.fbo);
  gl.blitFramebuffer(sx, sy, sx + w, sy + h, dx, dy, dx + w, dy + h, gl.COLOR_BUFFER_BIT, gl.NEAREST);
  gl.bindFramebuffer(gl.READ_FRAMEBUFFER, null);
  gl.bindFramebuffer(gl.DRAW_FRAMEBUFFER, null);
}

export function drawFullscreen(gl: GL) {
  gl.drawArrays(gl.TRIANGLES, 0, 3);
}

// MARK: Half floats

const f32 = new Float32Array(1);
const u32 = new Uint32Array(f32.buffer);

export function toHalf(v: number): number {
  if (Number.isNaN(v)) return 0;
  f32[0] = v;
  const x = u32[0];
  const sign = (x >>> 16) & 0x8000;
  let exp = ((x >>> 23) & 0xff) - 127 + 15;
  let mant = x & 0x7fffff;
  if (exp <= 0) {
    if (exp < -10) return sign;
    mant = (mant | 0x800000) >>> (1 - exp);
    return sign | ((mant + 0x1000) >>> 13);
  }
  if (exp >= 31) return sign | 0x7c00;
  mant += 0x1000;
  if (mant & 0x800000) {
    mant = 0;
    exp++;
    if (exp >= 31) return sign | 0x7c00;
  }
  return sign | (exp << 10) | (mant >>> 13);
}

export function floatsToHalves(src: Float32Array): Uint16Array {
  const out = new Uint16Array(src.length);
  for (let i = 0; i < src.length; i++) out[i] = src[i] === 0 ? 0 : toHalf(src[i]);
  return out;
}
