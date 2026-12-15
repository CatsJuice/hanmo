// Port of apps/ios/Hanmo/Desk/PaperSwap.swift and Shaders/PaperSwap.metal: changing the sheet
// crumples the old one into a ball and throws it into a waste-paper basket that pops up from
// the bottom left, while the new sheet unrolls onto the desk. Played in its own layer over the
// stage: two small WebGL canvases for the sheets, two 2D canvases for the basket.
import type { Rect } from '../gfx/compositor';

/** When each part of the scene plays, in seconds from the confirmation. */
const T = {
  crumple: [0, 0.7],
  rise: 0.05,
  toss: [0.7, 1.3],
  unroll: [0.6, 1.75],
  drop: [1.6, 2.05],
  /** The live sheet takes over from the picture of the new one. */
  reveal: 1.75,
  total: 2.1,
} as const;

const progress = (t: number, [a, b]: readonly [number, number]) => Math.min(1, Math.max(0, (t - a) / (b - a)));

export interface PaperSwapOptions {
  /** Pictures of the old and the new sheet, and where each lies on the page, CSS px. */
  old: ImageData;
  fresh: ImageData;
  from: Rect;
  to: Rect;
  /**
   * The top of the dock along the bottom, in portrait, CSS px: the basket stands on it and
   * slides in from the side instead of rising from the bottom edge.
   */
  floor?: number;
  /** The live sheet may show again. */
  onReveal: () => void;
  onDone: () => void;
}

export function reducedMotion() {
  return matchMedia('(prefers-reduced-motion: reduce)').matches;
}

const VERT = `#version 300 es
void main() {
  vec2 p = vec2(gl_VertexID == 1 ? 3.0 : -1.0, gl_VertexID == 2 ? 3.0 : -1.0);
  gl_Position = vec4(p, 0.0, 1.0);
}`;

const COMMON = `#version 300 es
precision highp float;
uniform sampler2D uImage;
uniform vec2 uSize;   // the sheet, CSS px
uniform vec2 uCanvas; // the canvas, device px
uniform float uDpr;
uniform float uT;
out vec4 outColor;
vec2 hash2(vec2 p) {
  p = vec2(dot(p, vec2(127.1, 311.7)), dot(p, vec2(269.5, 183.3)));
  return fract(sin(p) * 43758.5453);
}
float rectReach(vec2 dir, vec2 hs) {
  vec2 a = abs(dir);
  return min(hs.x / max(a.x, 1e-4), hs.y / max(a.y, 1e-4));
}
vec4 cells(vec2 q) {
  vec2 g = floor(q), f = fract(q);
  float d1 = 8.0, d2 = 8.0;
  vec2 cell = g;
  for (int j = -1; j <= 1; j++) {
    for (int i = -1; i <= 1; i++) {
      vec2 o = vec2(float(i), float(j));
      vec2 r = o + hash2(g + o) - f;
      float d = dot(r, r);
      if (d < d1) { d2 = d1; d1 = d; cell = g + o; }
      else if (d < d2) { d2 = d; }
    }
  }
  return vec4(sqrt(d1), sqrt(d2), cell);
}
vec4 sheet(vec2 p) { return texture(uImage, p / uSize); }
vec2 here() { return vec2(gl_FragCoord.x, uCanvas.y - gl_FragCoord.y) / uDpr; }
`;

/** The sheet crumpled `uT` (0 flat … 1 a ball) of the way, about its centre. */
const CRUMPLE = `${COMMON}
uniform float uSeed;
const float PI = 3.14159265;
float crumpleHeight(vec2 q) {
  float h = 0.0, amp = 1.0, f = 1.0;
  for (int o = 0; o < 3; o++) {
    vec4 c = cells(q * f + float(o) * 17.0);
    float side = hash2(c.zw + 3.3).x < 0.5 ? -1.0 : 1.0;
    h += amp * side * (c.y - c.x);
    amp *= 0.42;
    f *= 2.1;
  }
  return h;
}
void main() {
  float t = uT;
  float e = t * t * (3.0 - 2.0 * t);
  vec2 hs = uSize * 0.5;
  vec2 p = here() - hs;
  float rho = length(p);
  vec2 dir = rho > 1e-3 ? p / rho : vec2(1.0, 0.0);
  float phi = atan(dir.y, dir.x);
  float m = min(hs.x, hs.y);
  float ballR = m * 0.42;
  float seed = uSeed;
  float lump = 0.09 * sin(3.0 * phi + seed * 6.1) + 0.06 * sin(5.0 * phi + seed * 2.3) + 0.04 * sin(9.0 * phi + seed * 4.7);
  float jag = 0.04 * sin(17.0 * phi + seed * 9.0) + 0.025 * sin(29.0 * phi + seed * 3.0) + 0.015 * sin(53.0 * phi + seed);
  float reach = rectReach(dir, hs);
  float edge = mix(reach, ballR * (1.0 + lump + 0.6 * jag), e) + m * jag * 0.6 * sin(PI * e);
  if (rho > edge + 1.0) { outColor = vec4(0.0); return; }
  float s = min(rho / edge, 1.0);

  float scale = mix(m, ballR, e);
  vec2 q = p / scale * mix(1.3, 1.9, e) + seed * 7.0;
  const float eps = 0.015;
  float h = crumpleHeight(q);
  vec2 slope = vec2(crumpleHeight(q + vec2(eps, 0.0)) - h, crumpleHeight(q + vec2(0.0, eps)) - h) / eps;

  float twist = e * 0.8 * (1.0 - s);
  float sn = sin(twist), cs = cos(twist);
  vec2 rd = vec2(dir.x * cs - dir.y * sn, dir.x * sn + dir.y * cs);
  vec2 src = hs + rd * s * rectReach(rd, hs) + e * m * (0.025 * slope + 0.3 * vec2(h, -h));
  src = clamp(src, vec2(1.0), uSize - 1.0);
  vec4 c = sheet(src);

  float dome = sqrt(max(0.0, 1.0 - s * s));
  vec3 ball = normalize(vec3(p / edge, dome + 0.15));
  vec3 n = normalize(mix(vec3(0.0, 0.0, 1.0), ball, e) + vec3(-slope * 0.32 * e, 0.0));
  vec3 l = normalize(vec3(-0.45, -0.6, 0.9));
  float lit = clamp(dot(n, l), 0.0, 1.0);
  float glint = pow(clamp(dot(reflect(-l, n), vec3(0.0, 0.0, 1.0)), 0.0, 1.0), 18.0);
  float shade = mix(1.0, 0.56 + 0.56 * lit + 0.12 * glint, e);
  shade *= mix(1.0, 0.76 + 0.24 * smoothstep(0.0, 0.4, dome), e);
  float a = clamp(edge - rho + 0.5, 0.0, 1.0) * c.a;
  outColor = vec4(c.rgb * shade * a, a);
}`;

/** The sheet unrolled `uT` of the way down from a roll of radius `uR0` at its top edge. */
const UNROLL = `${COMMON}
uniform float uPad;
uniform float uR0;
const float PI = 3.14159265;
void main() {
  vec2 pos = here();
  float y = pos.y - uPad;
  float h = uSize.y;
  float d = h * uT;
  float rest = h - d;
  if (rest > 0.5) {
    float r = max(2.5, uR0 * sqrt(rest / h));
    float u = (y - d) / r;
    if (abs(u) <= 1.0) {
      float as = asin(u);
      float top = PI - as;
      float most = rest / r;
      float th = top <= most ? top : (as >= 0.0 && as <= most ? as : -1.0);
      if (th >= 0.0) {
        vec4 c = sheet(vec2(pos.x, d + r * th));
        float ny = sin(th), nz = -cos(th);
        float lit = clamp(-0.35 * ny + 0.94 * nz, 0.0, 1.0);
        float shade = 0.5 + 0.55 * lit + 0.12 * pow(lit, 24.0);
        outColor = vec4(c.rgb * shade * c.a, c.a);
        return;
      }
    }
  }
  if (y >= 0.0 && y < d) {
    vec4 c = sheet(vec2(pos.x, y));
    outColor = vec4(c.rgb * c.a, c.a);
  } else outColor = vec4(0.0);
}`;

/** One sheet drawn through one shader on its own small canvas. */
class SheetLayer {
  readonly canvas = document.createElement('canvas');
  private gl: WebGL2RenderingContext | null;
  private prog: WebGLProgram | null = null;
  private uniforms = new Map<string, WebGLUniformLocation | null>();

  constructor(
    frag: string,
    image: ImageData,
    readonly cssW: number,
    readonly cssH: number,
    readonly sheet: { w: number; h: number },
    private dpr: number,
  ) {
    const c = this.canvas;
    c.width = Math.max(1, Math.round(cssW * dpr));
    c.height = Math.max(1, Math.round(cssH * dpr));
    Object.assign(c.style, { position: 'absolute', left: '0', top: '0', width: `${cssW}px`, height: `${cssH}px`, transformOrigin: '50% 50%' });
    const gl = (this.gl = c.getContext('webgl2', { premultipliedAlpha: true, alpha: true, antialias: false }));
    if (!gl) return;
    const shader = (type: number, src: string) => {
      const s = gl.createShader(type)!;
      gl.shaderSource(s, src);
      gl.compileShader(s);
      if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) console.warn(gl.getShaderInfoLog(s));
      return s;
    };
    const prog = gl.createProgram()!;
    gl.attachShader(prog, shader(gl.VERTEX_SHADER, VERT));
    gl.attachShader(prog, shader(gl.FRAGMENT_SHADER, frag));
    gl.linkProgram(prog);
    if (!gl.getProgramParameter(prog, gl.LINK_STATUS)) {
      console.warn(gl.getProgramInfoLog(prog));
      return;
    }
    this.prog = prog;
    gl.useProgram(prog);
    const tex = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, tex);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, image);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    gl.viewport(0, 0, c.width, c.height);
  }

  private loc(name: string) {
    if (!this.uniforms.has(name)) this.uniforms.set(name, this.gl!.getUniformLocation(this.prog!, name));
    return this.uniforms.get(name)!;
  }

  draw(values: Record<string, number>) {
    const gl = this.gl;
    if (!gl || !this.prog) return;
    gl.uniform2f(this.loc('uSize'), this.sheet.w, this.sheet.h);
    gl.uniform2f(this.loc('uCanvas'), this.canvas.width, this.canvas.height);
    gl.uniform1f(this.loc('uDpr'), this.dpr);
    gl.uniform1i(this.loc('uImage'), 0);
    for (const [k, v] of Object.entries(values)) gl.uniform1f(this.loc(k), v);
    gl.clearColor(0, 0, 0, 0);
    gl.clear(gl.COLOR_BUFFER_BIT);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
  }

  dispose() {
    this.gl?.getExtension('WEBGL_lose_context')?.loseContext();
  }
}

// MARK: The basket

const BAMBOO = 'rgb(204,163,102)';
const SHADOWED = 'rgb(120,84,46)';
const BRIGHT = 'rgb(240,207,145)';
const RIM = 'rgb(107,69,36)';
const rgba = (rgb: string, a: number) => rgb.replace('rgb(', 'rgba(').replace(')', `,${a})`);

const rimY = (h: number) => h * 0.13;

/** A woven bamboo waste-paper basket, the inside and back of the rim, or the body and the front. */
function drawBasket(part: 'back' | 'front', w: number, h: number, dpr: number) {
  const c = document.createElement('canvas');
  c.width = Math.round(w * dpr);
  c.height = Math.round(h * dpr);
  Object.assign(c.style, { position: 'absolute', left: '0', top: '0', width: `${w}px`, height: `${h}px`, transformOrigin: '50% 100%' });
  const ctx = c.getContext('2d')!;
  ctx.scale(dpr, dpr);
  const cx = w / 2, rx = w / 2 - 4, ry = h * 0.11, top = rimY(h), brx = w * 0.36, bry = h * 0.06, bottom = h - bry - 2;
  /** A point on the ring at height `f` (0 rim … 1 bottom), angle `a` (0 right, π/2 front). */
  const point = (f: number, a: number): [number, number] => {
    const x = rx + (brx - rx) * f, y = ry + (bry - ry) * f;
    return [cx + x * Math.cos(a), top + (bottom - top) * f + y * Math.sin(a)];
  };
  const arc = (f: number, a0: number, a1: number, start: boolean) => {
    for (let k = 0; k <= 32; k++) {
      const [x, y] = point(f, a0 + ((a1 - a0) * k) / 32);
      if (k === 0 && start) ctx.moveTo(x, y);
      else ctx.lineTo(x, y);
    }
  };
  ctx.lineCap = 'round';

  if (part === 'back') {
    // The shadow it casts on the desk.
    ctx.save();
    ctx.translate(cx, bottom + bry * 0.7);
    ctx.scale(brx * 1.3, bry * 1.4);
    const sh = ctx.createRadialGradient(0, 0, 0, 0, 0, 1);
    sh.addColorStop(0, 'rgba(0,0,0,0.38)');
    sh.addColorStop(1, 'rgba(0,0,0,0)');
    ctx.fillStyle = sh;
    ctx.beginPath();
    ctx.arc(0, 0, 1, 0, Math.PI * 2);
    ctx.fill();
    ctx.restore();

    const inside = ctx.createLinearGradient(0, top - ry, 0, top + ry);
    inside.addColorStop(0, 'rgb(36,23,13)');
    inside.addColorStop(1, 'rgb(84,56,31)');
    ctx.fillStyle = inside;
    ctx.beginPath();
    ctx.ellipse(cx, top, rx, ry, 0, 0, Math.PI * 2);
    ctx.fill();
    ctx.beginPath();
    arc(0, Math.PI, Math.PI * 2, true);
    ctx.strokeStyle = RIM;
    ctx.lineWidth = 6;
    ctx.stroke();
    ctx.strokeStyle = rgba(BRIGHT, 0.35);
    ctx.lineWidth = 1.2;
    ctx.stroke();
    return c;
  }

  const body = new Path2D();
  {
    // Along the bottom, up the right side, back along the front of the rim.
    const pts: [number, number][] = [];
    for (let k = 0; k <= 32; k++) pts.push(point(1, Math.PI - (Math.PI * k) / 32));
    for (let k = 0; k <= 32; k++) pts.push(point(0, (Math.PI * k) / 32));
    pts.forEach(([x, y], i) => (i ? body.lineTo(x, y) : body.moveTo(x, y)));
    body.closePath();
  }
  const fill = ctx.createLinearGradient(cx - rx, 0, cx + rx, 0);
  fill.addColorStop(0, SHADOWED);
  fill.addColorStop(0.18, BAMBOO);
  fill.addColorStop(0.38, BRIGHT);
  fill.addColorStop(0.65, BAMBOO);
  fill.addColorStop(1, SHADOWED);
  ctx.fillStyle = fill;
  ctx.fill(body);

  ctx.save();
  ctx.clip(body);
  // Upright slats, fading towards the sides where they turn away.
  ctx.lineWidth = 1.2;
  for (let k = 1; k < 16; k++) {
    const a = (Math.PI * k) / 16;
    ctx.beginPath();
    ctx.moveTo(...point(0, a));
    ctx.lineTo(...point(1, a));
    ctx.strokeStyle = rgba(SHADOWED, 0.35 * Math.sin(a));
    ctx.stroke();
  }
  // Bands woven across, each with a lit upper edge.
  for (let f = 0.2; f <= 0.93; f += 0.18) {
    ctx.beginPath();
    arc(f, Math.PI, 0, true);
    ctx.setLineDash([7, 3]);
    ctx.lineCap = 'butt';
    ctx.lineWidth = 5;
    ctx.strokeStyle = rgba(SHADOWED, 0.45);
    ctx.stroke();
    ctx.setLineDash([]);
    ctx.save();
    ctx.translate(0, -2.2);
    ctx.lineWidth = 1;
    ctx.strokeStyle = rgba(BRIGHT, 0.4);
    ctx.stroke();
    ctx.restore();
  }
  ctx.restore();

  ctx.lineCap = 'round';
  ctx.beginPath();
  arc(0, Math.PI, 0, true);
  ctx.strokeStyle = RIM;
  ctx.lineWidth = 6;
  ctx.stroke();
  ctx.save();
  ctx.translate(0, -1.5);
  ctx.strokeStyle = rgba(BRIGHT, 0.55);
  ctx.lineWidth = 1.2;
  ctx.stroke();
  ctx.restore();
  return c;
}

// MARK: The scene

export function playPaperSwap(o: PaperSwapOptions) {
  const dpr = Math.min(2, devicePixelRatio || 1);
  const sw = innerWidth, sh = innerHeight;
  const { from, to } = o;

  const root = document.createElement('div');
  // Nothing gets written while the sheets change.
  Object.assign(root.style, { position: 'fixed', left: '0', top: '0', right: '0', bottom: '0', zIndex: '20', overflow: 'hidden', touchAction: 'none' });
  root.setAttribute('aria-hidden', 'true');

  const r0 = Math.min(44, Math.max(14, to.h * 0.07));
  const pad = r0 + 4;
  const unroll = new SheetLayer(UNROLL, o.fresh, to.w, to.h + 2 * pad, to, dpr);
  unroll.canvas.style.transform = `translate(${to.x}px, ${to.y - pad}px)`;
  unroll.canvas.style.filter = 'drop-shadow(0 4px 7px rgba(0,0,0,0.28))';
  const ball = new SheetLayer(CRUMPLE, o.old, from.w, from.h, from, dpr);

  const k = Math.min(sw, sh) < 600 ? 0.8 : 1;
  const bw = 120 * k, bh = 128 * k;
  const bottom = o.floor !== undefined ? o.floor - 8 : sh - 24;
  const basket = { x: 28, y: bottom - bh };
  const back = drawBasket('back', bw, bh, dpr);
  const front = drawBasket('front', bw, bh, dpr);
  root.append(unroll.canvas, back, ball.canvas, front);
  document.body.append(root);

  const seed = Math.random() * 10;
  const mouth = { x: basket.x + bw / 2, y: basket.y + rimY(bh) };
  const ballRadius = (Math.min(from.w, from.h) / 2) * 0.42;
  const endScale = (bw * 0.2) / Math.max(ballRadius, 1);
  const p0 = { x: from.x + from.w / 2, y: from.y + from.h / 2 };
  const p1 = { x: mouth.x, y: mouth.y + bh * 0.3 };
  const control = { x: (p0.x + p1.x) / 2, y: Math.max(40, Math.min(p0.y, p1.y) - sh * 0.3) };

  const start = performance.now();
  let revealed = false;
  const frame = () => {
    const t = (performance.now() - start) / 1000;
    if (!revealed && t >= T.reveal) {
      revealed = true;
      o.onReveal();
    }
    if (t >= T.total) {
      unroll.dispose();
      ball.dispose();
      root.remove();
      o.onDone();
      return;
    }

    // The new sheet.
    const pu = progress(t, T.unroll);
    const fadeIn = Math.min(1, Math.max(0, (t - T.unroll[0]) / 0.1));
    const fadeOut = 1 - progress(t, [T.reveal, T.reveal + 0.15]);
    const showUnroll = t >= T.unroll[0] && fadeOut > 0;
    unroll.canvas.style.display = showUnroll ? '' : 'none';
    if (showUnroll) {
      unroll.canvas.style.opacity = `${Math.min(fadeIn, fadeOut)}`;
      unroll.draw({ uT: 1 - Math.pow(1 - pu, 3), uPad: pad, uR0: r0 });
    }

    // The basket: springing up (sliding in onto the dock, in portrait), flinching as the ball
    // lands, leaving the way it came.
    const r = t - T.rise;
    const spring = r <= 0 ? 0 : 1 - Math.exp(-7 * r) * Math.cos(11 * r);
    let lift = 0, slide = 0, squash = 0, tilt = 0;
    const landed = t - T.toss[1];
    if (landed > 0 && landed < 0.3) {
      squash = Math.sin((landed / 0.3) * Math.PI) * Math.exp(-landed * 4);
      tilt = 4 * Math.sin(landed * 25) * Math.exp(-landed * 8);
    }
    const fall = progress(t, T.drop);
    if (o.floor !== undefined) {
      // In from off the left edge, leaning back as it brakes; out the same way.
      const away = basket.x + bw + 40;
      slide = -(1 - spring) * away - fall * fall * away;
      tilt += 8 * (1 - spring) - 8 * fall;
    } else {
      lift = (1 - spring) * (bh + 60) + fall * fall * (bh + 120);
      tilt -= 10 * fall;
    }
    const bt = `translate(${basket.x + slide}px, ${basket.y + lift}px) rotate(${tilt}deg) scale(${1 + 0.07 * squash}, ${1 - 0.1 * squash})`;
    back.style.transform = bt;
    front.style.transform = bt;

    // The old sheet: crumpled, then thrown along a parabola into the basket's mouth.
    const showBall = t < T.toss[1];
    ball.canvas.style.display = showBall ? '' : 'none';
    if (showBall) {
      const c = progress(t, T.crumple);
      const u = progress(t, T.toss);
      const a = (1 - u) * (1 - u), b = 2 * u * (1 - u), d = u * u;
      const x = a * p0.x + b * control.x + d * p1.x, y = a * p0.y + b * control.y + d * p1.y;
      const scale = 1 + (endScale - 1) * (1 - Math.pow(1 - u, 2));
      ball.canvas.style.transform = `translate(${x - from.w / 2}px, ${y - from.h / 2}px) scale(${scale}) rotate(${c * 20 + u * 540}deg)`;
      ball.canvas.style.filter = `drop-shadow(0 4px 6px rgba(0,0,0,${0.22 + 0.1 * c}))`;
      ball.draw({ uT: c, uSeed: seed });
    }
    requestAnimationFrame(frame);
  };
  frame();
}
