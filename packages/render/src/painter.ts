// Flat 2D drawing into the default framebuffer: rounded rectangles (fill, gradient, border and a
// soft shadow, from a signed distance) and textured sprites. Everything is in device pixels with y
// running down, premultiplied, and may be turned about its centre.
import { Program, type GL } from './gl';

const QUAD_VS = /* glsl */ `#version 300 es
precision highp float;
uniform vec4 uQuad;     // x0, y0, x1, y1: the area to shade, before turning
uniform vec2 uView;     // framebuffer size
uniform vec4 uTurn;     // pivot x, y, cos, sin
out vec2 vLocal;        // the point in the unturned frame
void main() {
  vec2 c = vec2(float(gl_VertexID & 1), float(gl_VertexID >> 1));
  vec2 p = mix(uQuad.xy, uQuad.zw, c);
  vLocal = p;
  vec2 d = p - uTurn.xy;
  p = uTurn.xy + vec2(d.x * uTurn.z - d.y * uTurn.w, d.x * uTurn.w + d.y * uTurn.z);
  gl_Position = vec4(p.x / uView.x * 2.0 - 1.0, 1.0 - p.y / uView.y * 2.0, 0.0, 1.0);
}`;

const RECT_FS = /* glsl */ `#version 300 es
precision highp float;
in vec2 vLocal;
uniform vec4 uBox;      // centre x, y, half width, half height
uniform float uRadius;
uniform vec4 uFill;     // top colour, straight alpha
uniform vec4 uFill2;    // bottom colour
uniform vec4 uStroke;   // colour
uniform float uStrokeW;
uniform vec4 uShadow;   // offset x, y, sigma, 0
uniform vec4 uShadowC;
uniform float uOpacity;
uniform float uAA;      // the width of a pixel in this frame
uniform float uSoft;    // a blur's sigma, px: the edges go soft (0: crisp)
out vec4 outColor;

float sdBox(vec2 p, vec2 b, float r) {
  vec2 q = abs(p) - b + r;
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

void main() {
  vec2 p = vLocal - uBox.xy;
  float r = min(uRadius, min(uBox.z, uBox.w));
  float d = sdBox(p, uBox.zw, r);
  float cover = uSoft > 0.0 ? 1.0 / (1.0 + exp(1.702 * d / uSoft)) : clamp(0.5 - d / uAA, 0.0, 1.0);
  vec4 res = vec4(0.0);
  if (uShadowC.a > 0.0) {
    float ds = sdBox(p - uShadow.xy, uBox.zw, r);
    float s = max(uShadow.z, 0.5);
    // A logistic curve close to the Gaussian's integral.
    float a = uShadowC.a / (1.0 + exp(1.702 * ds / s));
    res = vec4(uShadowC.rgb * a, a);
    // With nothing to fill, the rect only casts a shadow for something drawn over it: the shadow
    // stays outside, so it never shows through that thing while it fades.
    if (uFill.a <= 0.0 && uFill2.a <= 0.0) res *= 1.0 - cover;
  }
  if (cover > 0.0) {
    float k = clamp((p.y + uBox.w) / max(2.0 * uBox.w, 1e-4), 0.0, 1.0);
    vec4 fill = mix(uFill, uFill2, k);
    vec4 c = vec4(fill.rgb * fill.a, fill.a);
    if (uStrokeW > 0.0) {
      float inner = uSoft > 0.0 ? 1.0 / (1.0 + exp(1.702 * (d + uStrokeW) / uSoft)) : clamp(0.5 - (d + uStrokeW) / uAA, 0.0, 1.0);
      float line = 1.0 - inner;
      vec4 sc = vec4(uStroke.rgb * uStroke.a, uStroke.a);
      c = sc * line + c * (1.0 - sc.a * line);
    }
    c *= cover;
    res = c + res * (1.0 - c.a);
  }
  outColor = res * uOpacity;
}`;

const SPRITE_FS = /* glsl */ `#version 300 es
precision highp float;
in vec2 vLocal;
uniform sampler2D uTex;
uniform vec4 uDest;     // x0, y0, 1 / w, 1 / h
uniform vec4 uUV;       // u0, v0, u1, v1
uniform vec4 uTint;     // premultiplied multiplier
uniform float uRadius;  // rounded corners, px
uniform vec2 uHalf;
uniform float uBlur;    // Gaussian sigma, px (0: sharp)
out vec4 outColor;
vec4 tap(vec2 f) {
  return all(greaterThanEqual(f, vec2(0.0))) && all(lessThanEqual(f, vec2(1.0))) ? texture(uTex, mix(uUV.xy, uUV.zw, f)) : vec4(0.0);
}
void main() {
  vec2 f = (vLocal - uDest.xy) * uDest.zw;
  vec4 c;
  if (uBlur > 0.0) {
    // A disc of taps on a golden-angle spiral, weighted into a Gaussian.
    vec4 acc = vec4(0.0);
    float wsum = 0.0;
    for (int i = 0; i < 40; i++) {
      float fi = float(i) + 0.5;
      float r = sqrt(fi / 40.0) * 2.6;
      float a = fi * 2.39996;
      float w = exp(-0.5 * r * r);
      acc += tap(f + vec2(cos(a), sin(a)) * r * uBlur * uDest.zw) * w;
      wsum += w;
    }
    c = acc / wsum * uTint;
  } else {
    c = texture(uTex, mix(uUV.xy, uUV.zw, f)) * uTint;
  }
  if (uRadius > 0.0) {
    vec2 p = (f - 0.5) * 2.0 * uHalf;
    vec2 q = abs(p) - uHalf + uRadius;
    float d = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - uRadius;
    c *= clamp(0.5 - d, 0.0, 1.0);
  }
  outColor = c;
}`;

export interface RectStyle {
  fill?: [number, number, number, number];
  /** A vertical gradient: `fill` at the top, this at the bottom. */
  fill2?: [number, number, number, number];
  stroke?: [number, number, number, number];
  strokeWidth?: number;
  shadow?: { dx: number; dy: number; blur: number; color: [number, number, number, number] };
  opacity?: number;
  /** Radians about the centre. */
  rotate?: number;
  /** Softens the edges like a Gaussian blur of this sigma, px. */
  blur?: number;
}

export interface SpriteStyle {
  /** Premultiplied multiplier: white at full strength shows the texture as it is. */
  tint?: [number, number, number, number];
  opacity?: number;
  rotate?: number;
  uv?: [number, number, number, number];
  radius?: number;
  /** A Gaussian blur of this sigma, px: the sprite spreads past its rectangle by 2.6 sigma. */
  blur?: number;
}

export class Painter {
  private rect: Program;
  private sprite: Program;
  private vao: WebGLVertexArrayObject;
  viewW = 1;
  viewH = 1;

  constructor(readonly gl: GL) {
    this.rect = new Program(gl, QUAD_VS, RECT_FS);
    this.sprite = new Program(gl, QUAD_VS, SPRITE_FS);
    this.vao = gl.createVertexArray()!;
  }

  private prepare(p: Program, x0: number, y0: number, x1: number, y1: number, cx: number, cy: number, rotate: number) {
    const gl = this.gl;
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.viewport(0, 0, this.viewW, this.viewH);
    gl.bindVertexArray(this.vao);
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    p.use()
      .f4('uQuad', [x0, y0, x1, y1])
      .f2('uView', this.viewW, this.viewH)
      .f4('uTurn', [cx, cy, Math.cos(rotate), Math.sin(rotate)]);
  }

  /** The area a rectangle draws on, shadow included, before turning. */
  static rectReach(x: number, y: number, w: number, h: number, s: RectStyle) {
    let pad = 1.5 + (s.blur ?? 0) * 3;
    if (s.shadow && s.shadow.color[3] > 0) pad = Math.max(pad, s.shadow.blur * 3 + Math.max(Math.abs(s.shadow.dx), Math.abs(s.shadow.dy)) + 1);
    return { x0: x - pad, y0: y - pad, x1: x + w + pad, y1: y + h + pad };
  }

  fillRect(x: number, y: number, w: number, h: number, radius: number, s: RectStyle) {
    const q = Painter.rectReach(x, y, w, h, s);
    const cx = x + w / 2, cy = y + h / 2;
    this.prepare(this.rect, q.x0, q.y0, q.x1, q.y1, cx, cy, s.rotate ?? 0);
    const fill = s.fill ?? [0, 0, 0, 0];
    this.rect
      .f4('uBox', [cx, cy, w / 2, h / 2])
      .f1('uRadius', radius)
      .f4('uFill', fill)
      .f4('uFill2', s.fill2 ?? fill)
      .f4('uStroke', s.stroke ?? [0, 0, 0, 0])
      .f1('uStrokeW', s.stroke ? s.strokeWidth ?? 1 : 0)
      .f4('uShadow', [s.shadow?.dx ?? 0, s.shadow?.dy ?? 0, s.shadow?.blur ?? 0, 0])
      .f4('uShadowC', s.shadow?.color ?? [0, 0, 0, 0])
      .f1('uOpacity', s.opacity ?? 1)
      .f1('uAA', 1)
      .f1('uSoft', s.blur ?? 0);
    this.gl.drawArrays(this.gl.TRIANGLE_STRIP, 0, 4);
  }

  drawSprite(tex: WebGLTexture, x: number, y: number, w: number, h: number, s: SpriteStyle = {}) {
    const cx = x + w / 2, cy = y + h / 2;
    const blur = s.blur ?? 0;
    const e = blur > 0 ? Math.ceil(blur * 2.6) + 1 : 0;
    this.prepare(this.sprite, x - e, y - e, x + w + e, y + h + e, cx, cy, s.rotate ?? 0);
    const o = s.opacity ?? 1;
    const t = s.tint ?? [1, 1, 1, 1];
    this.sprite
      .f4('uDest', [x, y, 1 / Math.max(w, 1e-4), 1 / Math.max(h, 1e-4)])
      .f4('uUV', s.uv ?? [0, 0, 1, 1])
      .f4('uTint', [t[0] * o, t[1] * o, t[2] * o, t[3] * o])
      .f1('uRadius', s.radius ?? 0)
      .f2('uHalf', w / 2, h / 2)
      .f1('uBlur', blur)
      .tex('uTex', 0, tex);
    this.gl.drawArrays(this.gl.TRIANGLE_STRIP, 0, 4);
  }
}
