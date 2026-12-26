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
    float r = min(uRadius, min(uHalf.x, uHalf.y));
    vec2 p = (f - 0.5) * 2.0 * uHalf;
    vec2 q = abs(p) - uHalf + r;
    float d = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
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

/**
 * A program and what its uniforms were last set to. A panel is some hundred rectangles and pieces
 * of lettering, most of them alike in all but place and colour, so most of what each would hand
 * the GPU is what the one before it did: only what differs is sent. (The values stay with the
 * program whatever is drawn in between; nothing else sets these programs' uniforms.)
 */
class Quad {
  private last: Record<string, number[]> = {};
  private locs: Record<string, WebGLUniformLocation | null> = {};

  constructor(
    private gl: GL,
    readonly program: Program,
  ) {}

  private loc(name: string) {
    const l = this.locs[name];
    return l !== undefined ? l : (this.locs[name] = this.program.loc(name) ?? null);
  }

  f1(name: string, a: number) {
    const v = this.last[name];
    if (v) {
      if (v[0] === a) return;
      v[0] = a;
    } else this.last[name] = [a];
    this.gl.uniform1f(this.loc(name), a);
  }

  f2(name: string, a: number, b: number) {
    const v = this.last[name];
    if (v) {
      if (v[0] === a && v[1] === b) return;
      v[0] = a; v[1] = b;
    } else this.last[name] = [a, b];
    this.gl.uniform2f(this.loc(name), a, b);
  }

  f4(name: string, a: number, b: number, c: number, d: number) {
    const v = this.last[name];
    if (v) {
      if (v[0] === a && v[1] === b && v[2] === c && v[3] === d) return;
      v[0] = a; v[1] = b; v[2] = c; v[3] = d;
    } else this.last[name] = [a, b, c, d];
    this.gl.uniform4f(this.loc(name), a, b, c, d);
  }

  i1(name: string, a: number) {
    const v = this.last[name];
    if (v) {
      if (v[0] === a) return;
      v[0] = a;
    } else this.last[name] = [a];
    this.gl.uniform1i(this.loc(name), a);
  }
}

const NONE = [0, 0, 0, 0] as const;

export class Painter {
  private rect: Quad;
  private sprite: Quad;
  private vao: WebGLVertexArrayObject;
  viewW = 1;
  viewH = 1;
  /** The program the context is set up for, while nothing else has drawn since. */
  private live: Quad | null = null;
  private liveTex: WebGLTexture | null = null;
  private liveW = 0;
  private liveH = 0;

  constructor(readonly gl: GL) {
    this.rect = new Quad(gl, new Program(gl, QUAD_VS, RECT_FS));
    this.sprite = new Quad(gl, new Program(gl, QUAD_VS, SPRITE_FS));
    this.vao = gl.createVertexArray()!;
  }

  /**
   * Something else has used the context (another renderer, a texture made or bound): the next
   * thing drawn here sets it up again. Whoever draws between two of the painter's calls says so.
   */
  interrupted() {
    this.live = null;
    this.liveTex = null;
  }

  private prepare(p: Quad, x0: number, y0: number, x1: number, y1: number, cx: number, cy: number, rotate: number) {
    const gl = this.gl;
    if (this.live !== p || this.liveW !== this.viewW || this.liveH !== this.viewH) {
      if (!this.live) {
        gl.bindFramebuffer(gl.FRAMEBUFFER, null);
        gl.bindVertexArray(this.vao);
        gl.enable(gl.BLEND);
        gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
      }
      gl.viewport(0, 0, this.viewW, this.viewH);
      p.program.use();
      this.live = p;
      this.liveW = this.viewW;
      this.liveH = this.viewH;
    }
    p.f4('uQuad', x0, y0, x1, y1);
    p.f2('uView', this.viewW, this.viewH);
    if (rotate) p.f4('uTurn', cx, cy, Math.cos(rotate), Math.sin(rotate));
    // Not turned, the pivot does not matter.
    else p.f4('uTurn', 0, 0, 1, 0);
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
    const rot = s.rotate ?? 0;
    this.prepare(this.rect, q.x0, q.y0, q.x1, q.y1, cx, cy, rot);
    const fill = s.fill ?? NONE, fill2 = s.fill2 ?? fill, stroke = s.stroke ?? NONE, sc = s.shadow?.color ?? NONE;
    const sdx = s.shadow?.dx ?? 0, sdy = s.shadow?.dy ?? 0;
    const cs = rot ? Math.cos(-rot) : 1, sn = rot ? Math.sin(-rot) : 0;
    const r = this.rect;
    r.f4('uBox', cx, cy, w / 2, h / 2);
    r.f1('uRadius', radius);
    r.f4('uFill', fill[0], fill[1], fill[2], fill[3]);
    r.f4('uFill2', fill2[0], fill2[1], fill2[2], fill2[3]);
    r.f4('uStroke', stroke[0], stroke[1], stroke[2], stroke[3]);
    r.f1('uStrokeW', s.stroke ? s.strokeWidth ?? 1 : 0);
    r.f4('uShadow', sdx * cs - sdy * sn, sdx * sn + sdy * cs, s.shadow?.blur ?? 0, 0);
    r.f4('uShadowC', sc[0], sc[1], sc[2], sc[3]);
    r.f1('uOpacity', s.opacity ?? 1);
    r.f1('uAA', 1);
    r.f1('uSoft', s.blur ?? 0);
    this.gl.drawArrays(this.gl.TRIANGLE_STRIP, 0, 4);
  }

  drawSprite(tex: WebGLTexture, x: number, y: number, w: number, h: number, s: SpriteStyle = {}) {
    const cx = x + w / 2, cy = y + h / 2;
    const blur = s.blur ?? 0;
    const e = blur > 0 ? Math.ceil(blur * 2.6) + 1 : 0;
    this.prepare(this.sprite, x - e, y - e, x + w + e, y + h + e, cx, cy, s.rotate ?? 0);
    const o = s.opacity ?? 1;
    const t = s.tint, uv = s.uv;
    const p = this.sprite;
    p.f4('uDest', x, y, 1 / Math.max(w, 1e-4), 1 / Math.max(h, 1e-4));
    if (uv) p.f4('uUV', uv[0], uv[1], uv[2], uv[3]);
    else p.f4('uUV', 0, 0, 1, 1);
    if (t) p.f4('uTint', t[0] * o, t[1] * o, t[2] * o, t[3] * o);
    else p.f4('uTint', o, o, o, o);
    p.f1('uRadius', s.radius ?? 0);
    p.f2('uHalf', w / 2, h / 2);
    p.f1('uBlur', blur);
    p.i1('uTex', 0);
    if (this.liveTex !== tex) {
      const gl = this.gl;
      gl.activeTexture(gl.TEXTURE0);
      gl.bindTexture(gl.TEXTURE_2D, tex);
      this.liveTex = tex;
    }
    this.gl.drawArrays(this.gl.TRIANGLE_STRIP, 0, 4);
  }

  dispose() {
    this.gl.deleteVertexArray(this.vao);
  }
}
