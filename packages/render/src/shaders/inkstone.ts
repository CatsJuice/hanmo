// GLSL ES 3.0 port of apps/ios/Hanmo/Shaders/Inkstone.metal: a white porcelain inkstone seen
// from above.
//
//   vel  (RG16F)  velocity of the ink in the pool, uv / second (stable-fluids solver)
//   prs  (R16F)   pressure
//   dye  (RGBA16F) r = streaks carried by the flow, gb = where the ink here has come from, as an
//                 offset in uv: it winds up the silk of gold ink
//   film (R16F)   ink left on the porcelain by 逼墨, at a finer grid
//   wave (RG16F)  r = surface height, g = previous height (ripples)
//
// uv runs y-down in every pass; the final picture turns gl_FragCoord around itself.

import { GOLD_GLSL } from './gold';

const HEAD = /* glsl */ `#version 300 es
precision highp float;
precision highp sampler2D;
in vec2 vUV;
out vec4 outColor;
uniform vec4 uBrush;    // tip uv.xy, velocity.xy (uv/s)
uniform vec4 uBrushB;   // in pool (0/1), pressure, stir radius, dt
uniform vec4 uFilm;     // film level left by the tuft, hover height, brush present, time
uniform vec4 uTuft;     // direction.xy (towards the handle), length, root radius
uniform vec4 uPrev;     // tip uv a frame ago, on the wall (0/1), film texel
uniform vec4 uBrushInk; // rgb of the handle, ripple impulse
uniform vec4 uPoolInk;  // pigment strength of the pool, w = 1 for the bowl of clear water
uniform vec4 uPx;       // view px.xy, sim texel.xy
uniform vec4 uWash;     // water bowl: pigment coming off the brush, how fast
uniform vec4 uOrigin;   // the view's lower left corner in the framebuffer (gl px), z = 1 for gold ink

const float RP = 0.60; // edge of the ink
// How readily the waterline follows the height of the surface at the wall.
const float HEAVE = 8.0;
const float RI = 0.80; // top of the wall
const float RO = 0.95; // outer edge

float saturate(float x) { return clamp(x, 0.0, 1.0); }
vec3 saturate(vec3 x) { return clamp(x, 0.0, 1.0); }
float ihash(vec2 p) {
  vec3 p3 = fract(vec3(p.xyx) * 0.1031);
  p3 += dot(p3, p3.yzx + 33.33);
  return fract((p3.x + p3.y) * p3.z);
}
float inoise(vec2 p) {
  vec2 i = floor(p), f = fract(p);
  vec2 u = f * f * (3.0 - 2.0 * f);
  return mix(mix(ihash(i), ihash(i + vec2(1, 0)), u.x),
             mix(ihash(i + vec2(0, 1)), ihash(i + vec2(1, 1)), u.x), u.y);
}
float brushFalloff(vec2 uv, vec2 center, float radius) {
  vec2 d = uv - center;
  return exp(-dot(d, d) / (radius * radius));
}
// How far from the tip the ink is taken along. A big tuft nearly fills the pool, but the ink
// slips in among its hairs: it does not push the whole of it about like a paddle.
float stirReach() { return min(uBrushB.z, 0.065 + 0.27 * uBrushB.z); }
`;

export const ADVECT_FS = HEAD + /* glsl */ `
uniform sampler2D uVel;
void main() {
  float dt = uBrushB.w;
  vec2 v = texture(uVel, vUV).xy;
  vec2 nv = texture(uVel, vUV - v * dt).xy * mix(0.988, 0.972, uOrigin.z); // gold is thick and sooner comes to rest
  // The tuft drags the ink around it along, and what it pushes ahead comes back round either
  // side: the curl of a stream function, so nothing piles up and eddies peel off behind.
  float reach = stirReach();
  vec2 d = vUV - uBrush.xy;
  float fall = brushFalloff(vUV, uBrush.xy, reach);
  float across = uBrush.z * d.y - uBrush.w * d.x;
  vec2 drag = uBrush.zw + across * 2.0 / (reach * reach) * vec2(-d.y, d.x);
  // Between its locks of hair a big tuft lets the ink through.
  float speed = length(uBrush.zw);
  float locks = inoise(vec2(across / max(speed, 1e-4) * 46.0, 7.0));
  drag *= 1.0 + 0.6 * (locks - 0.5) * smoothstep(0.08, 0.18, uBrushB.z);
  float hold = saturate(1.6 * fall) * uBrushB.x * smoothstep(0.0, 0.05, speed);
  nv = mix(nv, drag * min(1.0, fall * 1.6), hold * 0.85);
  float r = length(vUV * 2.0 - 1.0);
  nv *= 1.0 - smoothstep(RP - 0.07, RP, r);
  outColor = vec4(nv, 0.0, 1.0);
}`;

export const DIVERGENCE_FS = HEAD + /* glsl */ `
uniform sampler2D uVel;
void main() {
  vec2 t = uPx.zw;
  float l = texture(uVel, vUV - vec2(t.x, 0)).x, r = texture(uVel, vUV + vec2(t.x, 0)).x;
  float up = texture(uVel, vUV - vec2(0, t.y)).y, dn = texture(uVel, vUV + vec2(0, t.y)).y;
  outColor = vec4(0.5 * ((r - l) + (dn - up)), 0, 0, 1);
}`;

export const JACOBI_FS = HEAD + /* glsl */ `
uniform sampler2D uPrs;
uniform sampler2D uDvg;
void main() {
  vec2 t = uPx.zw;
  float sum = texture(uPrs, vUV - vec2(t.x, 0)).r + texture(uPrs, vUV + vec2(t.x, 0)).r
            + texture(uPrs, vUV - vec2(0, t.y)).r + texture(uPrs, vUV + vec2(0, t.y)).r;
  outColor = vec4((sum - texture(uDvg, vUV).r) * 0.25 * 0.999, 0, 0, 1);
}`;

export const PROJECT_FS = HEAD + /* glsl */ `
uniform sampler2D uVel;
uniform sampler2D uPrs;
void main() {
  vec2 t = uPx.zw;
  float l = texture(uPrs, vUV - vec2(t.x, 0)).r, r = texture(uPrs, vUV + vec2(t.x, 0)).r;
  float up = texture(uPrs, vUV - vec2(0, t.y)).r, dn = texture(uPrs, vUV + vec2(0, t.y)).r;
  vec2 v = texture(uVel, vUV).xy - 0.5 * vec2(r - l, dn - up);
  outColor = vec4(v, 0, 1);
}`;

export const DYE_FS = HEAD + /* glsl */ `
uniform sampler2D uDye;
uniform sampler2D uVel;
void main() {
  float dt = uBrushB.w;
  float r = length(vUV * 2.0 - 1.0);
  // Streaks ride the flow and slowly dissolve; gold silk offset stays bounded under repeated stirring.
  vec2 v = texture(uVel, vUV).xy;
  vec4 was = texture(uDye, vUV - v * dt);
  float streak = was.r;
  vec2 from = (was.gb - v * dt) / (1.0 + length(v) * dt * 0.85);
  float fl = length(from);
  if (fl > 1.25) from *= 1.25 / fl;
  streak *= 1.0 - mix(0.35, 0.12, uOrigin.z) * dt; // in gold the marks of stirring stay a while
  float speed = length(uBrush.zw);
  float fall = brushFalloff(vUV, uBrush.xy, stirReach() * 0.55) * uBrushB.x;
  float grainy = 0.55 + 0.9 * inoise(vUV * 90.0 + uFilm.w * 3.0);
  // In clear water only ink leaving the brush shows; in the ink it is the stirring itself.
  float source = uPoolInk.w > 0.5 ? uWash.w * (0.35 + min(speed, 2.0)) * 1.6 : min(speed, 2.0);
  streak = saturate(streak + fall * source * dt * 2.2 * grainy);
  streak *= 1.0 - smoothstep(RP - 0.03, RP + 0.01, r);
  outColor = vec4(streak, from, 1);
}`;

const FILM_COMMON = /* glsl */ `
float segmentDistance(vec2 p, vec2 a, vec2 b) {
  vec2 ab = b - a;
  float l2 = dot(ab, ab);
  float along = l2 > 1e-9 ? saturate(dot(p - a, ab) / l2) : 0.0;
  return length(p - a - ab * along);
}
// Seamless angular-radial noise sampled on the unit direction circle so there is no branch cut at ±pi.
float ringNoise(vec2 e, float r, float kAng, float kRad) {
  float z = r * kRad, zi = floor(z), zf = z - zi;
  float u = zf * zf * (3.0 - 2.0 * zf);
  vec2 p = e * kAng;
  return mix(inoise(p + vec2(zi * 17.3, zi * 31.7)),
             inoise(p + vec2((zi + 1.0) * 17.3, (zi + 1.0) * 31.7)), u);
}
// Thickness below which ink clings to the glaze instead of running.
float filmPin(vec2 uv) {
  vec2 c = uv * 2.0 - 1.0;
  float r = length(c);
  vec2 e = r > 1e-4 ? c / r : vec2(1.0, 0.0);
  float streaks = ringNoise(e, r, 70.0, 5.0) * (0.5 + ringNoise(e, r + 3.5, 19.0, 2.0));
  return 0.012 + 0.05 * streaks + 0.012 * inoise(uv * 60.0);
}
`;

export const FILM_FS = HEAD + FILM_COMMON + /* glsl */ `
uniform sampler2D uFilmT;
void main() {
  float dt = uBrushB.w;
  float tx = uPrev.w;
  vec2 c = vUV * 2.0 - 1.0;
  float r = length(c);
  vec2 e = r > 1e-4 ? c / r : vec2(1.0, 0.0);
  vec2 tng = vec2(-e.y, e.x);

  // Downhill is towards the pool; runs wander a little and some lanes are faster than others.
  float wander = (ringNoise(e, r, 11.0, 18.0) - 0.5) * 1.1;
  vec2 down = normalize(-e + tng * wander);
  float slope = 0.06 + 0.94 * (1.0 - smoothstep(RI - 0.05, RI + 0.03, r));
  float lane = 0.35 + 1.5 * pow(ringNoise(e, r + 1.6, 34.0, 2.5), 1.6);

  float pin = filmPin(vUV);
  float h = texture(uFilmT, vUV).r;
  float held = min(h, pin);

  vec2 up = vUV - down * tx * 1.5;
  float mHere = max(0.0, h - pin);
  float mUp = max(0.0, texture(uFilmT, up).r - filmPin(up));
  float m = max(mHere, mUp);
  float speed = slope * lane * (0.006 + 0.22 * m + 0.55 * m * m) * (1.0 - 0.65 * uOrigin.z);
  vec2 src = vUV - down * min(speed, 0.6) * dt;
  float arriving = max(0.0, texture(uFilmT, src).r - filmPin(src));
  // Beads pull their neighbours in sideways (surface tension).
  float side = max(texture(uFilmT, vUV + tng * tx * 1.5).r, texture(uFilmT, vUV - tng * tx * 1.5).r);
  arriving *= 1.0 - 0.9 * dt * saturate((side - h) * 3.0);
  arriving *= 1.0 - 0.12 * dt;

  // The stain dries off slowly so the stone does not end up black.
  held *= 1.0 - 0.035 * dt;
  float f = held + arriving;

  // The tuft drawn over the porcelain lays down a streaky sheet of ink along its path.
  if (uPrev.z > 0.5 && uFilm.x > 0.001) {
    float d = segmentDistance(vUV, uPrev.xy, uBrush.xy);
    float rad = uTuft.w * (0.75 + 0.9 * uBrushB.y);
    vec2 mv = uBrush.xy - uPrev.xy;
    vec2 across = length(mv) > 1e-5 ? vec2(-mv.y, mv.x) / length(mv) : tng;
    float lat = dot(vUV, across);
    float bristle = 0.6 + 0.55 * inoise(vec2(lat * 240.0, 3.0)) * (0.6 + 0.8 * inoise(vec2(lat * 60.0, 11.0)));
    float edge = 1.0 - smoothstep(rad * 0.7, rad, d + (inoise(vUV * 120.0) - 0.5) * rad * 0.14);
    float ridge = 1.0 + 0.9 * smoothstep(rad * 0.45, rad * 0.85, d);
    f = max(f, uFilm.x * edge * bristle * ridge);
  }
  f = min(f, 1.8);
  // Whatever reaches the pool joins it; nothing clings past the outer lip.
  f *= smoothstep(RP - 0.035, RP - 0.005, r) * (1.0 - smoothstep(RO - 0.03, RO - 0.005, r));
  outColor = vec4(f, 0, 0, 1);
}`;

export const WAVE_FS = HEAD + /* glsl */ `
uniform sampler2D uWave;
void main() {
  vec2 t = uPx.zw;
  vec2 c = vUV * 2.0 - 1.0;
  float r = length(c);
  vec2 e = r > 1e-4 ? c / r : vec2(0.0);
  // The wall reflects. A texel beyond it repeats the surface at the wall, so a ripple arrives
  // there at full height and the water rides up and down the porcelain instead of being
  // pinned level at the edge.
  vec2 p = e * min(r, RP - 2.0 * t.x) * 0.5 + 0.5;
  vec2 hc = texture(uWave, p).rg;
  float lap = texture(uWave, p - vec2(t.x, 0)).r + texture(uWave, p + vec2(t.x, 0)).r
            + texture(uWave, p - vec2(0, t.y)).r + texture(uWave, p + vec2(0, t.y)).r - 4.0 * hc.r;
  float h = hc.r + (hc.r - hc.g) * mix(0.975, 0.9, uOrigin.z) + 0.23 * lap;
  h += brushFalloff(p, uBrush.xy, uBrushB.z * 0.5) * uBrushInk.w * (1.0 - 0.4 * uOrigin.z);
  h *= mix(0.996, 0.965, uOrigin.z);
  outColor = vec4(h, hc.r, 0, 1);
}`;

export const RENDER_FS = HEAD + GOLD_GLSL + /* glsl */ `
uniform sampler2D uDye;
uniform sampler2D uWave;
uniform sampler2D uPrs;
uniform sampler2D uFilmT;

float capsuleSD(vec2 p, vec2 a, vec2 b, float ra, float rb) {
  vec2 ba = b - a;
  float h = length(ba);
  if (h <= abs(rb - ra) + 1e-4) return rb >= ra ? length(p - b) - rb : length(p - a) - ra;
  vec2 ax = ba / h;
  vec2 q = vec2(abs(dot(p - a, vec2(-ax.y, ax.x))), dot(p - a, ax));
  float bb = (ra - rb) / h;
  float aa = sqrt(1.0 - bb * bb);
  float k = dot(q, vec2(-bb, aa));
  if (k < 0.0) return length(q) - ra;
  if (k > aa * h) return length(q - vec2(0.0, h)) - rb;
  return dot(q, vec2(aa, bb)) - ra;
}

vec4 over(vec4 dst, vec3 rgb, float a) {
  return vec4(rgb * a + dst.rgb * (1.0 - a), a + dst.a * (1.0 - a));
}

// Gold lying in the bowl, after a photograph: burnt orange where it turns from the light, clear
// yellow where it faces it.
vec3 goldPool(float tone) {
  vec3 c = mix(vec3(0.60, 0.30, 0.0), vec3(0.76, 0.47, 0.0), smoothstep(0.0, 0.35, tone));
  c = mix(c, vec3(0.87, 0.65, 0.01), smoothstep(0.28, 0.62, tone));
  c = mix(c, vec3(0.97, 0.83, 0.04), smoothstep(0.58, 0.92, tone));
  return mix(c, vec3(1.0, 0.95, 0.50), smoothstep(0.92, 1.3, tone));
}
vec2 goldTwist(vec2 p, vec2 o, float turn, float size) {
  vec2 d = p - o;
  float a = turn * exp(-dot(d, d) / (size * size));
  float k = cos(a), q = sin(a);
  return o + vec2(d.x * k - d.y * q, d.x * q + d.y * k);
}
// The silk of a pool that has been stirred and left: flakes lie along the way the brush last
// drove them, so plain blots are wound up by a few eddies. x = the bands, y = the hair-fine
// streaks in them, both about -0.5...0.5.
vec2 goldSilk(vec2 c) {
  // Left as after a few turns of the brush: the middle went round, the rim stayed behind.
  float a = 3.0 * dot(c, c) - 3.4 * (1.0 - smoothstep(0.06, 0.56, length(c - vec2(0.03, 0.02)))), k = cos(a), q = sin(a);
  vec2 p = vec2(c.x * k - c.y * q, c.x * q + c.y * k);
  p = goldTwist(p, vec2(-0.26, 0.20), -2.0, 0.20);
  p = goldTwist(p, vec2(0.24, -0.30), 1.9, 0.22);
  p = goldTwist(p, vec2(0.07, 0.05), 6.2, 0.33);
  p += (vec2(inoise(c * 3.0 + 3.0), inoise(c * 3.0 + 17.0)) - 0.5) * 0.16;
  float broad = inoise(p * vec2(2.3, 4.2) + 5.3);
  float f = fract(broad * 2.6 + p.x * 0.8);
  float fold = smoothstep(0.0, 0.13, f) * (1.0 - smoothstep(0.13, 0.9, f));
  float where = smoothstep(0.35, 0.75, inoise(p * 2.7 + 71.0));
  float fine = inoise(p * vec2(7.0, 26.0) + 11.0) * 0.6 + inoise(p * vec2(15.0, 60.0) + 37.0) * 0.4 - 0.5;
  // Wound tighter than the pixels, they are just a sheen.
  float tight = length(fwidth(p));
  fine *= 1.0 - smoothstep(0.015, 0.05, tight);
  where *= 1.0 - smoothstep(0.03, 0.08, tight);
  return vec2((broad - 0.5) * 1.15 + (fold - 0.35) * 0.55 * where, fine);
}

void main() {
  vec2 uv = vec2((gl_FragCoord.x - uOrigin.x) / uPx.x, 1.0 - (gl_FragCoord.y - uOrigin.y) / uPx.y);
  vec2 c = uv * 2.0 - 1.0;
  float r = length(c);
  vec2 e = r > 1e-4 ? c / r : vec2(0.0);
  float aa = 2.5 / uPx.x;
  vec3 L = normalize(vec3(-0.45, -0.6, 0.66));

  // Shadow on the desk, dying away inside the view.
  float sr = length(c - vec2(0.008, 0.018));
  vec4 outc = vec4(0.0, 0.0, 0.0, 0.42 * (1.0 - smoothstep(RO - 0.08, RO + 0.03, sr)));

  // Ink left on the porcelain.
  float ft = uPrev.w;
  float film = texture(uFilmT, uv).r;
  vec2 gf = vec2(texture(uFilmT, uv + vec2(ft, 0)).r - texture(uFilmT, uv - vec2(ft, 0)).r,
                 texture(uFilmT, uv + vec2(0, ft)).r - texture(uFilmT, uv - vec2(0, ft)).r);
  float wetFilm = smoothstep(0.1, 0.3, film);

  // Porcelain: flat rim, rounded lip, wall sloping into the well.
  float wall = smoothstep(RP - 0.03, RP + 0.04, r) * (1.0 - smoothstep(RI - 0.05, RI + 0.02, r));
  float lip = smoothstep(RO - 0.075, RO, r);
  vec3 n = normalize(vec3(-e * wall * 0.95 + e * lip * 1.2, 1.0));
  float ndl = saturate(dot(n, L));
  vec3 porcelain = vec3(0.985, 0.98, 0.965) * (0.56 + 0.62 * ndl);
  vec3 H = normalize(L + vec3(0.0, 0.0, 1.0));
  porcelain += pow(saturate(dot(n, H)), 48.0) * 0.3 * (wall + lip);
  porcelain *= 1.0 - 0.06 * smoothstep(RI - 0.01, RI + 0.004, r) * (1.0 - smoothstep(RI + 0.004, RI + 0.03, r));

  float streak = texture(uDye, uv).r;

  // Where the surface stands high at the wall the liquid has climbed the slope a little, and
  // where it is low the porcelain shows. Every pixel out along a radius reads the same stretch
  // of the edge, so the waterline stays one clean curve.
  vec2 t = uPx.zw;
  vec2 edge = e * (RP - 3.0 * t.x) * 0.5 + 0.5;
  vec2 along = vec2(-e.y, e.x) * t.x * 1.5;
  float he = (texture(uWave, edge + along).r + texture(uWave, edge - along).r) * 0.5 * HEAVE;
  float rp = RP + 0.013 * he / (1.0 + abs(he));

  float depth = 1.0 - smoothstep(rp - 0.11, rp + 0.012, r);
  float liquid = 1.0 - smoothstep(rp - 0.004, rp + 0.012, r);
  float rimDark = saturate(length(gf) * 5.0) * (1.0 - wetFilm);
  float thick = depth * 8.0 + (film * 3.2 + rimDark * 0.3 + wetFilm * film * 4.0) * (1.0 - liquid);
  bool water = uPoolInk.w > 0.5;
  if (water) {
    thick = depth * (0.9 + 0.5 * smoothstep(rp, 0.0, r));
    porcelain *= mix(vec3(1.0), vec3(0.90, 0.955, 0.965), depth);
    // A cobalt line round the rim tells the bowl from the inkstone.
    float line = exp(-pow((r - 0.875) / 0.007, 2.0));
    porcelain = mix(porcelain, vec3(0.16, 0.3, 0.58) * (0.6 + 0.5 * ndl), line * 0.85);
  }
  vec3 col = porcelain * exp(-uPoolInk.rgb * thick);
  if (water) col *= exp(-uWash.rgb * streak * 1.6 * depth);
  vec3 nf = normalize(vec3(n.xy - gf * 1.6 * wetFilm, n.z));
  float gloss = pow(saturate(dot(nf, H)), 110.0) * 0.4 + pow(saturate(dot(nf, H)), 10.0) * 0.035;
  col += gloss * wetFilm * (1.0 - liquid);

  // Liquid surface: ripples and the pressure of the stirred flow bend what it mirrors.
  vec2 gh = vec2(texture(uWave, uv + vec2(t.x, 0)).r - texture(uWave, uv - vec2(t.x, 0)).r,
                 texture(uWave, uv + vec2(0, t.y)).r - texture(uWave, uv - vec2(0, t.y)).r);
  vec2 gp = vec2(texture(uPrs, uv + vec2(t.x, 0)).r - texture(uPrs, uv - vec2(t.x, 0)).r,
                 texture(uPrs, uv + vec2(0, t.y)).r - texture(uPrs, uv - vec2(0, t.y)).r);
  vec2 gs = vec2(texture(uDye, uv + vec2(t.x, 0)).r - texture(uDye, uv - vec2(t.x, 0)).r,
                 texture(uDye, uv + vec2(0, t.y)).r - texture(uDye, uv - vec2(0, t.y)).r);
  vec2 slope = gh * 2.2 + gp * 9.0 + gs * 0.25;
  vec3 ns = normalize(vec3(-slope, 1.0));

  vec2 q = ns.xy * 2.4 + c * 0.55;
  vec2 ql = q - vec2(-0.15, -0.17);
  ql = vec2(ql.x * 0.82 + ql.y * 0.57, -ql.x * 0.57 + ql.y * 0.82) / vec2(0.20, 0.085);
  float dl = dot(ql, ql);
  float light = (1.0 - smoothstep(0.2, 1.9, dl)) * 0.16 + exp(-dl * 1.6) * 0.07 + exp(-dl * 0.25) * 0.05;
  vec2 qb = (q - vec2(0.2, 0.22)) / vec2(0.16, 0.07);
  float bounce = exp(-dot(qb, qb) * 1.2) * 0.035;
  float sky = 0.028 + 0.045 * saturate(0.5 - 0.5 * (c.y + ns.y * 3.0));
  float glint = pow(saturate(dot(ns, H)), 90.0) * 0.5;
  vec3 warm = vec3(1.0, 0.975, 0.93);

  // The brush mirrored in the ink.
  float mirror = 0.0, shade = 0.0;
  vec3 mirrorTint = vec3(0.0);
  float ring = 0.0;
  if (uFilm.z > 0.5) {
    float hgt = uFilm.y;
    vec2 wob = ns.xy * (0.05 + 0.1 * hgt);
    vec2 p = uv + wob;
    vec2 dir = uTuft.xy;
    vec2 tip = uBrush.xy;
    vec2 root = tip + dir * uTuft.z;
    float rr = uTuft.w;
    float soft = 0.006 + 0.05 * hgt;
    float sdt = capsuleSD(p, tip, root, 0.003, rr);
    float sdh = capsuleSD(p, root, root + dir * 1.2, rr * 0.82, rr * 0.82);
    float away = saturate(dot(p - tip, dir) / 0.55);
    float fade = (1.0 - away) * (1.0 - away) / (1.0 + 5.0 * hgt);
    float tuftA = (1.0 - smoothstep(-soft, soft, sdt)) * fade;
    float handleA = (1.0 - smoothstep(-soft, soft, sdh)) * fade * (1.0 - tuftA);
    mirror = tuftA * 0.75 + handleA * 0.35;
    // Gold is too dull to mirror it: the brush only shades it softly, and the point, under the
    // paste, not at all.
    shade = (1.0 - smoothstep(-0.03, 0.06, capsuleSD(uv - vec2(0.012, 0.016), tip, root, 0.003, rr))) * fade
          * smoothstep(0.02, 0.16, dot(uv - tip, dir));
    float lat = dot(p - tip, vec2(-dir.y, dir.x)) / max(rr, 1e-3);
    mirrorTint = uBrushInk.rgb * handleA * 0.13 * (1.0 - 0.5 * lat * lat);
    float touching = (1.0 - smoothstep(0.0, 0.05, hgt)) * uBrushB.x;
    float dr = length(uv - tip) - (0.012 + rr * 0.45 * uBrushB.y);
    ring = exp(-dr * dr / 0.00003) * 0.16 * touching;
  }

  vec3 swirl = water ? vec3(0.0) : mix(vec3(0.42, 0.42, 0.44), exp(-uPoolInk.rgb * 0.35), 0.5) * streak * 0.22;
  vec3 reflected = warm * (light + bounce) * (1.0 - mirror) + sky * (1.0 - 0.6 * mirror) + mirrorTint + glint + ring;
  col += liquid * (reflected + swirl * (0.4 + 0.6 * depth));
  float men = exp(-pow((r - rp) / 0.007, 2.0));
  col += men * (0.05 + 0.13 * saturate(-dot(e, L.xy) * 1.4));

  if (uOrigin.z > 0.5) {
    // 泥金: a film of metal powder rather than a dye.
    float cover = 1.0 - exp(-(depth * 9.0 + film * 7.0 * (1.0 - liquid)));
    // Steep ripples are held back, or the whole pool turns to glare and black.
    vec2 swell = slope * 1.5 + gs * 2.2;
    swell *= 0.42 / (0.42 + length(swell));
    // At rest it is a level mirror, dull like satin, that climbs the porcelain at the edge.
    float climb = smoothstep(rp - 0.09, rp, r);
    vec2 lean = -swell - e * climb * climb * 0.5;
    vec2 lq = (c + lean * 0.8 - vec2(-0.12, -0.16)) / 0.42;
    float lamp = exp(-dot(lq, lq));
    vec2 silk = goldSilk(c + texture(uDye, uv).gb * 2.0);
    float still = 0.37 + 0.32 * lamp + 0.75 * dot(lean, GOLD_LIGHT) + max(silk.x, -0.42) * (0.50 + 0.25 * lamp)
                + silk.y * (0.12 + 0.12 * lamp) + 0.12 * streak;
    vec2 wallN = n.xy * 0.5 - gf * 2.4;
    float tone = mix(0.50 + 0.8 * dot(wallN, GOLD_LIGHT), still, liquid);
    // The powder is too fine to see grain by grain.
    tone += (inoise(uv * 260.0) - 0.5) * (0.04 + 0.07 * lamp * liquid);
    vec3 metal = goldPool(tone);
    // The window, stretched thin where the surface curves up to the wall; stirring breaks it.
    float across = (r - (rp - 0.075) - swell.x * 0.12) / 0.034;
    float lit = dot(e, normalize(vec2(0.86, 0.5)) + swell * 0.6);
    float window = (1.0 - smoothstep(0.1, 1.0, abs(across) + 0.8 * smoothstep(0.99, 0.90, lit))) * smoothstep(0.90, 0.95, lit);
    float back = exp(-pow((r - (rp - 0.035)) / 0.012, 2.0)) * smoothstep(0.55, 0.95, dot(e, normalize(vec2(-0.92, 0.4))));
    metal = mix(metal, vec3(1.0, 0.985, 0.86), liquid * (1.0 - shade) * max(window * 0.9, back * 0.6));
    metal *= vec3(1.0) - vec3(0.14, 0.22, 0.30) * shade * liquid;
    metal += liquid * (glint * 0.3 + ring) + gloss * wetFilm * (1.0 - liquid);
    // The wall shades the ink under it.
    metal *= vec3(1.0) - vec3(0.2, 0.34, 0.4) * liquid * smoothstep(rp - 0.12, rp, r) * saturate(dot(e, L.xy) * 1.3);
    // and is lit by it in turn.
    porcelain *= mix(vec3(1.0), vec3(1.0, 0.90, 0.70), 0.8 * (1.0 - smoothstep(RP, RI + 0.02, r)));
    col = mix(porcelain, metal, cover);
  }

  float body = 1.0 - smoothstep(RO - aa, RO + aa, r);
  outColor = over(outc, col, body);
}`;
