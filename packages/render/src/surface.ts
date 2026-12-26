// Port of the `deskSurface` colour effect in apps/ios/Hanmo/Shaders/Surfaces.metal, painted into
// textures: the desk behind everything, and the swatches that show each material.
import type { DeskMaterial } from '@hanmo/core';
import { drawFullscreen, FULLSCREEN_VS, Program, type GL } from './gl';

const FS = /* glsl */ `#version 300 es
precision highp float;
uniform vec2 uSize;      // points
uniform float uScale;    // device px per point
uniform float uTop;      // gl_FragCoord.y of the picture's top edge
uniform float uKind;
uniform vec3 uDark;
uniform vec3 uLight;
uniform vec4 uP;         // board height, ring frequency, sheen, knots
out vec4 outColor;

float shash(vec2 p) {
  vec3 p3 = fract(vec3(p.xyx) * 0.1031);
  p3 += dot(p3, p3.yzx + 33.33);
  return fract((p3.x + p3.y) * p3.z);
}
float snoise(vec2 p) {
  vec2 i = floor(p), f = fract(p);
  vec2 u = f * f * (3.0 - 2.0 * f);
  return mix(mix(shash(i), shash(i + vec2(1, 0)), u.x), mix(shash(i + vec2(0, 1)), shash(i + vec2(1, 1)), u.x), u.y);
}
float sfbm(vec2 p) {
  float a = 0.5, s = 0.0;
  for (int i = 0; i < 4; i++) { s += a * snoise(p); p = p * 2.07 + 13.1; a *= 0.5; }
  return s / 0.9375;
}

vec3 timber(vec2 pos, vec3 dark, vec3 light, float plankH, float ringFreq, float knots) {
  float plank = floor(pos.y / plankH);
  float shift = shash(vec2(plank, 3.0));
  float boardL = plankH * 6.5;
  float bx = pos.x + shift * boardL;
  float board = floor(bx / boardL);
  float id = shash(vec2(plank * 7.0 + 1.0, board));
  vec2 q = vec2(pos.x * 0.0035 + id * 20.0, pos.y * 0.03 + id * 9.0);
  float warp = sfbm(vec2(q.x * 0.8, q.y * 0.35)) * 3.2;
  vec2 cell = vec2(floor(bx / 760.0), plank);
  float kh = shash(cell + 17.0);
  vec2 kc = vec2((cell.x + 0.25 + 0.5 * shash(cell + 5.0)) * 760.0, (plank + 0.3 + 0.4 * shash(cell + 9.0)) * plankH);
  vec2 kd = (vec2(bx, pos.y) - kc) / vec2(46.0, 15.0);
  float kr = length(kd);
  float knot = step(1.0 - knots, kh) * exp(-kr * kr * 0.55);
  float phase = (q.y + warp) * ringFreq + knot * (6.0 - kr * 3.0);
  float rings = 0.5 + 0.5 * sin(phase);
  rings = mix(rings, rings * rings, 0.5);
  float fibre = snoise(vec2(pos.x * 0.045, pos.y * 2.3 + id * 50.0));
  float fine = snoise(vec2(pos.x * 0.3, pos.y * 5.0));
  float tone = 0.55 * rings + 0.3 * fibre + 0.15 * fine;
  vec3 c = mix(dark, light, tone) * (0.86 + 0.28 * id);
  float pore = snoise(vec2(pos.x * 0.11, pos.y * 3.4 + 40.0)) * snoise(vec2(pos.x * 0.6, pos.y * 1.1));
  c *= 1.0 - 0.3 * smoothstep(0.42, 0.62, pore) * (0.4 + 0.6 * rings);
  c += light * 0.1 * smoothstep(0.72, 0.9, snoise(vec2(pos.x * 0.02 + 9.0, pos.y * 0.5)));
  c = mix(c, dark * 0.45, knot * smoothstep(1.3, 0.2, kr) * 0.9);
  float fy = fract(pos.y / plankH) * plankH;
  float seam = min(fy, plankH - fy);
  c *= 0.62 + 0.38 * smoothstep(0.0, 1.8, seam);
  c += light * 0.12 * (1.0 - smoothstep(0.0, 1.5, abs(fy - 2.6)));
  float fx = fract(bx / boardL) * boardL;
  c *= 0.7 + 0.3 * smoothstep(0.0, 1.5, min(fx, boardL - fx));
  return c;
}

vec3 bamboo(vec2 pos, vec3 dark, vec3 light) {
  float stripH = 46.0;
  float strip = floor(pos.y / stripH);
  float id = shash(vec2(strip, 11.0));
  float fy = fract(pos.y / stripH);
  float fibre = snoise(vec2(pos.x * 0.012, pos.y * 3.6 + id * 30.0));
  float fine = snoise(vec2(pos.x * 0.08, pos.y * 9.0));
  vec3 c = mix(dark, light, 0.35 + 0.4 * fibre + 0.2 * fine) * (0.85 + 0.3 * id);
  c *= 0.93 + 0.1 * sin(fy * 3.14159);
  float nodeL = 430.0;
  float nx = fract((pos.x + id * nodeL) / nodeL) * nodeL;
  float wob = (snoise(vec2(pos.y * 0.3, strip)) - 0.5) * 3.0;
  float nd = abs(nx - nodeL * 0.5 + wob);
  c *= 1.0 - 0.38 * (1.0 - smoothstep(0.5, 2.6, nd));
  c += light * 0.1 * (1.0 - smoothstep(2.0, 9.0, nd));
  c *= 1.0 - 0.22 * smoothstep(0.6, 0.78, snoise(vec2(pos.x * 0.25, pos.y * 6.0 + 3.0)));
  float seam = min(fy, 1.0 - fy) * stripH;
  c *= 0.68 + 0.32 * smoothstep(0.0, 1.4, seam);
  return c;
}

vec3 slate(vec2 pos, vec3 dark, vec3 light) {
  vec2 q = pos * 0.004;
  float cloud = sfbm(q * 1.3 + sfbm(q * 2.0) * 1.5);
  float layer = sfbm(vec2(pos.x * 0.002, pos.y * 0.02) + cloud);
  vec3 c = mix(dark, light, 0.25 + 0.5 * cloud + 0.25 * layer);
  float v = abs(sfbm(q * 2.2 + 31.0) - 0.5);
  c += light * 0.35 * (1.0 - smoothstep(0.0, 0.012, v)) * smoothstep(0.35, 0.7, sfbm(q * 0.9 + 4.0));
  float grit = shash(floor(pos * 1.5));
  c *= 0.94 + 0.1 * grit;
  c += 0.05 * step(0.992, grit);
  return c;
}

vec3 solid(vec2 pos, vec3 base) {
  float tooth = shash(floor(pos * 2.0)) - 0.5;
  float drift = sfbm(pos * 0.0025) - 0.5;
  return base * (1.0 + 0.012 * tooth + 0.03 * drift);
}

vec3 concrete(vec2 pos, vec3 dark, vec3 light) {
  vec2 q = pos * 0.0032;
  float cloud = sfbm(q + sfbm(q * 1.7 + 8.0) * 0.9);
  float sweep = sfbm(vec2(length(pos - vec2(-300.0, 1400.0)) * 0.018, atan(pos.y - 1400.0, pos.x + 300.0) * 3.0));
  vec3 c = mix(dark, light, 0.2 + 0.6 * cloud + 0.2 * sweep);
  float sand = shash(floor(pos * 1.8));
  c *= 0.96 + 0.07 * sand;
  float hole = snoise(pos * 0.35) * snoise(pos * 0.09 + 40.0);
  c *= 1.0 - 0.35 * smoothstep(0.62, 0.7, hole);
  return c;
}

void main() {
  vec2 pos = vec2(gl_FragCoord.x, uTop - gl_FragCoord.y) / uScale;
  vec3 c;
  if (uKind < 0.5) c = timber(pos, uDark, uLight, uP.x, uP.y, uP.w);
  else if (uKind < 1.5) c = bamboo(pos, uDark, uLight);
  else if (uKind < 2.5) c = slate(pos, uDark, uLight);
  else if (uKind < 3.5) c = solid(pos, uLight);
  else c = concrete(pos, uDark, uLight);
  float mood = uKind > 2.5 ? 0.22 : 1.0;
  vec2 uv = pos / uSize;
  float band = (uv.x * 0.8 + uv.y * 0.6 - 0.32) / 0.42;
  float lum = dot(c, vec3(0.3, 0.5, 0.2));
  c += uP.z * exp(-band * band) * (0.035 + 0.5 * lum) * vec3(1.0, 0.96, 0.9);
  vec2 v = uv - 0.5;
  c *= 1.0 - 0.55 * mood * dot(v, v);
  c *= 1.0 + mood * (0.05 - 0.14 * uv.y);
  outColor = vec4(c, 1.0);
}`;

export interface PaintedDesk {
  tex: WebGLTexture;
  fbo: WebGLFramebuffer;
  w: number;
  h: number;
  sig: string;
}

/**
 * Paints desk materials into textures, kept by name and painted again only when the material or
 * the size changes. A texture's first row is the bottom of the picture (draw it with v flipped).
 */
export class DeskPainter {
  private program: Program;
  private vao: WebGLVertexArrayObject;
  private painted = new Map<string, PaintedDesk>();

  constructor(readonly gl: GL) {
    this.program = new Program(gl, FULLSCREEN_VS, FS);
    this.vao = gl.createVertexArray()!;
  }

  /** `material` laid out over `width`×`height` points at `scale` device px per point. */
  texture(name: string, material: DeskMaterial, width: number, height: number, scale: number): PaintedDesk {
    const gl = this.gl;
    const w = Math.max(1, Math.round(width * scale)), h = Math.max(1, Math.round(height * scale));
    const sig = `${material.id}|${material.kind}|${material.dark.r},${material.dark.g},${material.dark.b}|${material.light.r},${material.light.g},${material.light.b}|${material.plank},${material.rings},${material.sheen},${material.knots}|${width}x${height}|${w}x${h}|${scale}`;
    let p = this.painted.get(name);
    if (p && p.sig === sig) return p;
    if (!p || p.w !== w || p.h !== h) {
      if (p) {
        gl.deleteTexture(p.tex);
        gl.deleteFramebuffer(p.fbo);
      }
      const tex = gl.createTexture()!;
      gl.bindTexture(gl.TEXTURE_2D, tex);
      gl.texStorage2D(gl.TEXTURE_2D, 1, gl.RGBA8, w, h);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
      const fbo = gl.createFramebuffer()!;
      gl.bindFramebuffer(gl.FRAMEBUFFER, fbo);
      gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, tex, 0);
      p = { tex, fbo, w, h, sig };
      this.painted.set(name, p);
    }
    p.sig = sig;
    gl.bindFramebuffer(gl.FRAMEBUFFER, p.fbo);
    gl.viewport(0, 0, w, h);
    gl.disable(gl.SCISSOR_TEST);
    gl.disable(gl.BLEND);
    gl.bindVertexArray(this.vao);
    const pr = this.program;
    pr.use();
    gl.uniform2f(pr.loc('uSize'), width, height);
    gl.uniform1f(pr.loc('uScale'), scale);
    gl.uniform1f(pr.loc('uTop'), h);
    gl.uniform1f(pr.loc('uKind'), material.kind);
    gl.uniform3f(pr.loc('uDark'), material.dark.r, material.dark.g, material.dark.b);
    gl.uniform3f(pr.loc('uLight'), material.light.r, material.light.g, material.light.b);
    pr.f4('uP', [material.plank, material.rings, material.sheen, material.knots]);
    drawFullscreen(gl);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    return p;
  }

  dispose() {
    const gl = this.gl;
    for (const p of this.painted.values()) {
      gl.deleteTexture(p.tex);
      gl.deleteFramebuffer(p.fbo);
    }
    this.painted.clear();
    gl.deleteVertexArray(this.vao);
  }
}

