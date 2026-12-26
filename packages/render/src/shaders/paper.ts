// GLSL ES 3.0 port of apps/ios/Hanmo/Shaders/Paper.metal.
//
//   wet   (RGBA16F)  rgb = mobile pigment (absorbance), a = water
//   dry   (RGBA16F)  rgb = pigment fixed in the fibres (absorbance)
//   fine  (RGBA16F)  the same at display resolution, and in a the film of gold (泥金) lying on the
//                    sheet: minus its thickness. Files from before there was gold hold numbers
//                    above zero there, which mean nothing.
//   paper (RGBA8)    r = permeability / 1.5, g = surface grain, b = visible fibre, a = gold flecks
//
// Colour on screen is `paper * exp(-(dry + wet))`, so overlapping washes darken the way real ink does.
// Gold does not dye the paper but covers it: `rgb` over gold is ink written on top of it, and what
// was under the gold is taken out when the gold is laid (see COVER_FS).
import { NOISE_GLSL } from '../gl';
import { GOLD_GLSL } from './gold';

const HEAD = /* glsl */ `#version 300 es
precision highp float;
precision highp int;
precision highp sampler2D;
${NOISE_GLSL}
float saturate(float x) { return clamp(x, 0.0, 1.0); }
`;

const FBM = /* glsl */ `
float fbm(vec2 p) {
  float a = 0.5, s = 0.0;
  for (int i = 0; i < 5; i++) {
    s += a * vnoise(p);
    p = p * 2.03 + 17.7;
    a *= 0.5;
  }
  return s / 0.96875;
}
`;

// MARK: Paper structure

export const PAPERGEN_FS = HEAD + FBM + /* glsl */ `
uniform vec4 uA; // seed, fibre amount, feature scale (px), flecks
out vec4 outColor;
void main() {
  vec2 p = gl_FragCoord.xy;
  float seed = uA.x, fibre = uA.y, s = uA.z;
  float cloud = fbm(p / (s * 16.0) + seed);
  float fine = fbm(p / (s * 2.4) + seed * 3.1);
  float tooth = vnoise(p / (s * 0.8) + seed * 7.0);
  float fib = 0.0;
  for (int i = 0; i < 4; i++) {
    float ang = seed + float(i) * 0.83;
    vec2 d = vec2(cos(ang), sin(ang));
    vec2 q = vec2(dot(p, d) / (s * 26.0), dot(p, vec2(-d.y, d.x)) / (s * 1.1));
    fib = max(fib, pow(vnoise(q + float(i) * 37.0), 7.0));
  }
  // Dense patches of pulp hold ink back; long fibres wick it along their length.
  float pulp = 0.45 * cloud + 0.35 * fine + 0.2 * tooth;
  float perm = clamp(0.2 + 2.3 * pulp * pulp + 0.9 * fib * fibre, 0.12, 1.5);
  float grain = saturate(0.5 * fine + 0.35 * tooth + 0.35 * fib * fibre);
  float fleck = 0.0;
  if (uA.w > 0.0) {
    float cs = s * 11.0;
    vec2 cell = floor(p / cs);
    float h = hash21(cell + seed);
    vec2 c = (cell + 0.25 + 0.5 * vec2(hash21(cell + 3.0), hash21(cell + 9.0))) * cs;
    vec2 d = (p - c) / cs;
    float ang = h * 40.0;
    d = vec2(d.x * cos(ang) - d.y * sin(ang), d.x * sin(ang) + d.y * cos(ang));
    float rad = 0.05 + 0.16 * hash21(cell + 21.0);
    float shape = max(abs(d.x), abs(d.y) * 1.6) + 0.08 * vnoise(p / (s * 0.9));
    fleck = h > 0.9 ? 1.0 - smoothstep(rad * 0.75, rad, shape) : 0.0;
  }
  outColor = vec4(perm / 1.5, grain, fib, fleck);
}`;

// MARK: Brush footprint

/** Instanced quad around one footprint; the footprint is handed to the fragment stage flat. */
export const STAMP_VS = /* glsl */ `#version 300 es
precision highp float;
layout(location = 0) in vec4 aTipRoot; // tip.xy, root.xy (sim px)
layout(location = 1) in vec4 aRadii;   // tip radius, root radius, dryness, distance along stroke
layout(location = 2) in vec4 aPigment; // rgb pigment, a water
layout(location = 3) in vec4 aMisc;    // edge raggedness, bristle seed, axis.xy
layout(location = 4) in vec4 aExtra;   // how far a wet edge feathers into the paper (px), thickness of the gold
layout(location = 5) in vec2 aCorner;  // per vertex: 0/1 corners of the quad
uniform vec2 uSimSize;
flat out vec4 sTipRoot;
flat out vec4 sRadii;
flat out vec4 sPigment;
flat out vec4 sMisc;
flat out vec4 sExtra;
void main() {
  vec2 lo = min(aTipRoot.xy - aRadii.x, aTipRoot.zw - aRadii.y) - 3.0 - aExtra.x;
  vec2 hi = max(aTipRoot.xy + aRadii.x, aTipRoot.zw + aRadii.y) + 3.0 + aExtra.x;
  vec2 px = mix(lo, hi, aCorner);
  sTipRoot = aTipRoot; sRadii = aRadii; sPigment = aPigment; sMisc = aMisc; sExtra = aExtra;
  gl_Position = vec4(px / uSimSize * 2.0 - 1.0, 0.0, 1.0);
}`;

const STAMP_CONTACT = /* glsl */ `
flat in vec4 sTipRoot;
flat in vec4 sRadii;
flat in vec4 sPigment;
flat in vec4 sMisc;
flat in vec4 sExtra;

// Teardrop: a capsule whose two ends have different radii (after Inigo Quilez).
float teardrop(vec2 p, vec2 a, vec2 b, float ra, float rb) {
  vec2 ba = b - a;
  float h = length(ba);
  if (h <= abs(rb - ra) + 1e-3) return rb >= ra ? length(p - b) - rb : length(p - a) - ra;
  vec2 ax = ba / h;
  vec2 q = vec2(abs(dot(p - a, vec2(-ax.y, ax.x))), dot(p - a, ax));
  float bb = (ra - rb) / h;
  float aa = sqrt(1.0 - bb * bb);
  float k = dot(q, vec2(-bb, aa));
  if (k < 0.0) return length(q) - ra;
  if (k > aa * h) return length(q - vec2(0.0, h)) - rb;
  return dot(q, vec2(aa, bb)) - ra;
}

vec4 paperAt(sampler2D paper, vec2 p) {
  ivec2 sz = textureSize(paper, 0);
  return texelFetch(paper, clamp(ivec2(p), ivec2(0), sz - 1), 0);
}

// Set by stampContact: how far inside the footprint the pixel is, and how loaded its hair.
float contactDepth, contactCarry;

// How much of the footprint actually touches the paper at this pixel. p is in sim px.
float stampContact(vec2 p, vec4 pt, float edge) {
  float d = teardrop(p, sTipRoot.xy, sTipRoot.zw, sRadii.x, sRadii.y);
  float grain = pt.g;
  float feather = sExtra.x;
  float cov = 1.0 - smoothstep(-edge - feather * 0.35, edge + feather, d + sMisc.x * ((grain - 0.5) * 4.0 + (pt.r - 0.4) * 3.0));

  // Bristles: each hair carries its own amount of ink; tracks stay coherent along the stroke.
  vec2 axis = sMisc.zw;
  float lat = dot(p - sTipRoot.zw, vec2(-axis.y, axis.x)) / max(sRadii.y, 0.5);
  float hairs = 7.0 + sRadii.y * 0.5;
  float along = sRadii.w + dot(p - sTipRoot.zw, axis);
  float bn = vnoise(vec2(lat * hairs + sMisc.y * 31.0, along * 0.006));
  float bfine = vnoise(vec2(lat * hairs * 3.3 + sMisc.y * 11.0, along * 0.02));
  float carry = 0.6 * bn + 0.4 * bfine;
  contactDepth = -d;
  contactCarry = carry;

  float dry = sRadii.z;
  float t = 0.24 + 0.4 * dry - 0.55 * (1.0 - smoothstep(0.0, 0.12, dry));
  float soft = 0.035 + 0.03 * saturate(dry);
  float hairShare = 0.62 + 0.2 * saturate(dry);
  float mask = smoothstep(t - soft, t + soft, hairShare * carry + (1.0 - hairShare) * grain);
  return cov * mask;
}
`;

/** The stroke in progress, max-blended so one stroke never builds on itself. */
export const STAMP_LAYER_FS = HEAD + STAMP_CONTACT + /* glsl */ `
uniform sampler2D uPaper;
out vec4 outColor;
void main() {
  vec2 p = gl_FragCoord.xy;
  outColor = sPigment * stampContact(p, paperAt(uPaper, p), 0.8);
}`;

/** The same footprint at display resolution: the pigment that fixes where the hairs touch. */
export const STAMP_FINE_FS = HEAD + STAMP_CONTACT + /* glsl */ `
uniform sampler2D uPaper;
uniform vec4 uA; // fine px per sim px, share of the pigment that fixes where it lands, sim size
out vec4 outColor;
void main() {
  vec2 p = gl_FragCoord.xy / uA.x;
  vec4 pt = texture(uPaper, p / uA.zw);
  pt.g = mix(pt.g, vnoise(p * 2.9 + 41.0), 0.3);
  float c = stampContact(p, pt, 0.8 / uA.x);
  float film = 0.0;
  if (sExtra.y > 0.0) {
    // Paste stands proud of the paper: rounded off towards its edges, combed by the hairs.
    float dome = sin(1.5708 * saturate(contactDepth / (0.6 * sRadii.y)));
    float t = sExtra.y * (0.45 + 0.55 * dome) * (0.65 + 0.7 * contactCarry);
    // The thickness that covers as much of the pixel as this film over its part of it.
    film = -log(1.0 - min(c * (1.0 - exp(-t)), 0.999));
  }
  outColor = vec4(sPigment.rgb * uA.y * c, film);
}`;

/** Ink seeping out of a resting brush: adds up over time. */
export const STAMP_SEEP_FS = HEAD + STAMP_CONTACT + /* glsl */ `
uniform sampler2D uPaper;
layout(location = 0) out vec4 outWet;
layout(location = 1) out vec4 outDry;
void main() {
  vec2 p = gl_FragCoord.xy;
  float a = stampContact(p, paperAt(uPaper, p), 0.8);
  outWet = vec4(sPigment.rgb * 0.2, sPigment.a) * a;
  outDry = vec4(sPigment.rgb * 0.8, 0.0) * a;
}`;

// Rubbing out. The target is blended as `dst * (1 - alpha)`, so the alpha returned is how much
// of the ink goes: a stretch of the rubber's path (a capsule), or everything inside the scissor
// rectangle for a whole cell.
const ERASE_HEAD = /* glsl */ `#version 300 es
precision highp float;
uniform vec4 uSeg;  // path a.xy, b.xy in target pixels
uniform vec4 uP;    // radius, feather, 0 path / 1 everything
float eraseMask(vec2 q) {
  if (uP.z > 0.5) return 1.0;
  vec2 ab = uSeg.zw - uSeg.xy;
  float t = clamp(dot(q - uSeg.xy, ab) / max(dot(ab, ab), 1e-6), 0.0, 1.0);
  float d = length(q - (uSeg.xy + ab * t));
  return 1.0 - smoothstep(uP.x - uP.y, uP.x, d);
}
`;

/** Rubs out of the wet and dry layers together. */
export const ERASE_FS = /* glsl */ `${ERASE_HEAD}
layout(location = 0) out vec4 outWet;
layout(location = 1) out vec4 outDry;
void main() {
  float m = eraseMask(gl_FragCoord.xy);
  outWet = vec4(0.0, 0.0, 0.0, m);
  outDry = outWet;
}`;

/** Rubs out of the detail layer. */
export const ERASE_FINE_FS = /* glsl */ `${ERASE_HEAD}
out vec4 outColor;
void main() { outColor = vec4(0.0, 0.0, 0.0, eraseMask(gl_FragCoord.xy)); }`;

/** Plain copy, used to fold a finished stroke into the sheet and to rescale saved detail. */
export const COPY_FS = /* glsl */ `#version 300 es
precision highp float;
in vec2 vUV;
uniform sampler2D uSrc;
out vec4 outColor;
void main() { outColor = texture(uSrc, vUV); }`;

/** Folds a finished stroke's detail into the sheet, where gold is kept as minus its thickness. */
export const FOLD_FS = /* glsl */ `#version 300 es
precision highp float;
in vec2 vUV;
uniform sampler2D uSrc;
out vec4 outColor;
void main() { outColor = texture(uSrc, vUV) * vec4(1.0, 1.0, 1.0, -1.0); }`;

/** Gold hides what it is laid over: blended as `dst.rgb * (1 - alpha)`. */
export const COVER_FS = /* glsl */ `#version 300 es
precision highp float;
in vec2 vUV;
uniform sampler2D uSrc;
layout(location = 0) out vec4 outWet;
layout(location = 1) out vec4 outDry;
void main() {
  outWet = vec4(0.0, 0.0, 0.0, 1.0 - exp(-texture(uSrc, vUV).a));
  outDry = outWet;
}`;

/** The same for the detail layer alone. */
export const COVER_FINE_FS = /* glsl */ `#version 300 es
precision highp float;
in vec2 vUV;
uniform sampler2D uSrc;
out vec4 outColor;
void main() { outColor = vec4(0.0, 0.0, 0.0, 1.0 - exp(-texture(uSrc, vUV).a)); }`;

/** Nothing: blended with MIN on alpha, it clears what old files hold there. */
export const NOTHING_FS = /* glsl */ `#version 300 es
precision highp float;
out vec4 outColor;
void main() { outColor = vec4(0.0); }`;

/** Moves what the stroke layer gained this frame onto the sheet. */
export const TRANSFER_FS = /* glsl */ `#version 300 es
precision highp float;
uniform sampler2D uLayer;
uniform sampler2D uDone;
uniform vec4 uA; // x fixes in the sim's dry layer, y stays mobile
layout(location = 0) out vec4 outWet;
layout(location = 1) out vec4 outDry;
void main() {
  ivec2 p = ivec2(gl_FragCoord.xy);
  vec4 d = max(texelFetch(uLayer, p, 0) - texelFetch(uDone, p, 0), vec4(0.0));
  outWet = vec4(d.rgb * uA.y, d.a);
  outDry = vec4(d.rgb * uA.x, 0.0);
}`;

// MARK: Capillary flow, evaporation, fixing

export const STEP_FS = /* glsl */ `#version 300 es
precision highp float;
precision highp int;
uniform sampler2D uWet;
uniform sampler2D uDry;
uniform sampler2D uPaper;
uniform vec4 uA; // diffusion, pigment mobility, fibre capacity, evaporation per step
uniform vec4 uB; // fixing per step, settle everything (0/1), max water, unused
layout(location = 0) out vec4 outWet;
layout(location = 1) out vec4 outDry;
float saturate(float x) { return clamp(x, 0.0, 1.0); }
void main() {
  ivec2 p = ivec2(gl_FragCoord.xy);
  ivec2 hi = textureSize(uWet, 0) - 1;
  vec4 c = texelFetch(uWet, p, 0);
  vec4 dr = texelFetch(uDry, p, 0);
  ivec2 offs[8] = ivec2[8](ivec2(1, 0), ivec2(-1, 0), ivec2(0, 1), ivec2(0, -1),
                           ivec2(1, 1), ivec2(-1, 1), ivec2(1, -1), ivec2(-1, -1));
  if (c == vec4(0.0)) {
    bool dryAround = true;
    for (int i = 0; i < 8; i++) {
      if (texelFetch(uWet, clamp(p + offs[i], ivec2(0), hi), 0).a > uA.z) {
        dryAround = false;
        break;
      }
    }
    if (dryAround) {
      outDry = dr;
      outWet = vec4(0.0);
      return;
    }
  }
  float permC = texelFetch(uPaper, p, 0).r * 1.5;
  float K = uA.x, mob = uA.y, cap = uA.z;
  float wc = c.a;
  vec3 concC = c.rgb / max(wc, 1e-3);
  float exC = max(0.0, wc - cap);
  // Saturated fibres conduct far better than damp ones: a compact, ragged wet front.
  float gC = min(0.15 + exC * 2.0, 1.3);
  float dW = 0.0;
  vec3 dP = vec3(0.0);
  for (int i = 0; i < 8; i++) {
    ivec2 q = clamp(p + offs[i], ivec2(0), hi);
    vec4 n = texelFetch(uWet, q, 0);
    float permN = texelFetch(uPaper, q, 0).r * 1.5;
    float k = K * (i < 4 ? 1.0 : 0.5) * 0.5 * (permC + permN);
    // Only water beyond what the fibres can hold moves, and only downhill.
    float exN = max(0.0, n.a - cap);
    float fin = k * min(0.15 + exN * 2.0, 1.3) * min(exN, max(0.0, n.a - wc));
    float fout = k * gC * min(exC, max(0.0, wc - n.a));
    dW += fin - fout;
    // Pigment only travels with a strong flow; the thin water at the front runs ahead clear.
    dP += mob * (fin * smoothstep(0.0, 0.1, exN) * n.rgb / max(n.a, 1e-3)
                 - fout * smoothstep(0.0, 0.1, exC) * concC);
  }
  float w = max(0.0, wc + dW);
  vec3 pg = max(vec3(0.0), c.rgb + dP);
  w = max(0.0, w - uA.w * (0.7 + 0.3 * permC));
  float f = saturate(uB.x + (1.0 - smoothstep(0.0, 0.05, w)) + uB.y);
  if (uB.y > 0.5) w = 0.0;
  outDry = vec4(dr.rgb + pg * f, dr.a);
  outWet = vec4(pg * (1.0 - f), min(w, uB.z));
}`;

// MARK: Presenting the sheet

export const COMPOSITE_FS = HEAD + GOLD_GLSL + /* glsl */ `
uniform sampler2D uWet;
uniform sampler2D uDry;
uniform sampler2D uPaperT;
uniform sampler2D uFine;
uniform sampler2D uStroke;
uniform sampler2D uCopyT;   // 字帖, premultiplied
uniform sampler2D uDecorT;  // 装饰, premultiplied, the whole sheet
uniform float uDecorOn;
uniform vec4 uCopy;         // centre uv.xy, size.xy in sheet widths
uniform vec4 uCopy2;        // cos, sin of its turn, opacity (0 = none)
uniform vec4 uRect;       // sheet origin.xy, size.xy in target px (y down)
uniform vec4 uTint;       // paper rgb, fibre visibility
uniform vec4 uGuide;      // style, rows, cols
uniform vec4 uGuideGrid;  // first cell's top left uv.xy, cell size uv.xy
uniform vec4 uGuideGap;   // gap between cells uv.xy
uniform vec4 uGuideColor; // rgb, alpha
uniform vec4 uHover;      // uv.xy, height 0…1, strength
uniform vec4 uMisc;       // fleck strength, 0 plain / 1 with shadow / 2 no paper, aspect (w/h), guides on/off
uniform float uViewH;     // target height in px, to turn gl_FragCoord.y downwards
uniform vec4 uGold;       // gold on the sheet (0/1), sheet size in cm
uniform vec4 uFineBounds; // UV bounds that can sample nonzero detail
uniform vec4 uStrokeBounds;
out vec4 outColor;

float lineMask(float dist, float halfWidth) {
  return 1.0 - smoothstep(halfWidth - 0.6, halfWidth + 0.6, dist);
}

// Thickness of the gold.
float goldFilm(vec2 uv) { return max(0.0, -texture(uFine, uv).a) + texture(uStroke, uv).a; }
// Its height: where it is thick already, more of it hardly shows.
float goldHeight(vec2 uv) { return 1.0 - exp(-goldFilm(uv) / 2.4); }

// The paper buckles a little under the paste as it dries, in long soft folds.
float goldFolds(vec2 p) {
  p += 1.1 * vec2(vnoise(p * 0.45 + 5.0), vnoise(p * 0.45 + 27.0));
  vec2 q = vec2(0.88 * p.x + 0.47 * p.y, -0.47 * p.x + 0.88 * p.y);
  // Tight in some places and slack in others.
  float tight = smoothstep(0.3, 0.75, vnoise(p * 0.38 + 53.0));
  return vnoise(q * vec2(0.40, 0.95) + 11.0) * 0.52 + vnoise(q * vec2(0.8, 2.6) + 31.0) * 0.17 * tight + vnoise(p * 2.4 + 71.0) * 0.045;
}

vec3 goldColor(vec2 uv, float wetness) {
  vec2 cm = uGold.yz;
  vec2 p = uv * cm;
  float pxCM = uRect.z / cm.x;
  float e = max(0.013, 0.8 / pxCM);
  vec2 dx = vec2(e / cm.x, 0.0), dy = vec2(0.0, e / cm.y);
  // Slopes: height over distance, both in cm.
  vec2 relief = vec2(goldHeight(uv + dx) - goldHeight(uv - dx), goldHeight(uv + dy) - goldHeight(uv - dy)) * 0.034 / (2.0 * e);
  float f = goldFolds(p);
  vec2 folds = vec2(goldFolds(p + vec2(0.05, 0.0)) - f, goldFolds(p + vec2(0.0, 0.05)) - f) / 0.05;
  // Flakes of the powder, each lying its own way.
  vec2 g = vec2(0.8 * p.x - 0.6 * p.y, 0.6 * p.x + 0.8 * p.y) * 64.0;
  vec2 flake = 1.3 * (vec2(vnoise(g), vnoise(g + 71.0)) - 0.5) + 0.6 * (vec2(vnoise(g * 0.37), vnoise(g * 0.37 + 19.0)) - 0.5);
  vec2 cell = floor(g * 0.8);
  float seen = clamp(pxCM / 50.0, 0.3, 1.0);
  vec3 n = normalize(vec3(-relief - folds * 1.05 - flake * 0.28 * seen, 1.0));
  float facing = dot(n.xy, GOLD_LIGHT);
  float tone = 0.62 + (0.85 + 0.2 * wetness) * facing + 0.06 * (0.5 - uv.y);
  // Now and then a flake catches the lamp.
  float spark = step(0.985, hash21(cell + 13.0)) * smoothstep(-0.1, 0.25, facing) * seen;
  vec3 c = goldRamp(tone + 0.35 * spark);
  // Still wet, it has a skin of water that mirrors the lamp itself.
  vec3 nw = normalize(vec3(-relief * 0.8 - folds * 0.8, 1.0));
  vec3 h = normalize(vec3(GOLD_LIGHT * 0.75, 0.66) + vec3(0.0, 0.0, 1.0));
  return c + wetness * 0.45 * pow(saturate(dot(nw, h)), 70.0);
}

void main() {
  vec2 fp = vec2(gl_FragCoord.x, uViewH - gl_FragCoord.y);
  vec2 uv = (fp - uRect.xy) / uRect.zw;

  if (any(lessThan(uv, vec2(0.0))) || any(greaterThan(uv, vec2(1.0)))) {
    if (uMisc.y < 0.5 || uMisc.y > 1.5) { outColor = vec4(0.0); return; }
    float lift = uRect.w * 0.006 + 3.0;
    vec2 q = fp - vec2(0.0, lift * 0.3);
    vec2 dd = max(max(uRect.xy - q, q - (uRect.xy + uRect.zw)), vec2(0.0));
    float away = length(dd);
    float fade = 1.0 - smoothstep(0.0, 1.0, away / (lift * 2.3));
    float a = 0.09 * fade * fade * fade;
    outColor = vec4(0.0, 0.0, 0.0, a);
    return;
  }

  vec4 pt = texture(uPaperT, uv);
  vec4 wet = texture(uWet, uv);
  vec3 dry = texture(uDry, uv).rgb;

  // Without the paper, the ink is worked out over white and the white is taken back out below.
  bool bare = uMisc.y > 1.5;
  vec3 col = bare ? vec3(1.0) : uTint.rgb;
  if (!bare) {
    col *= 1.0 - uTint.a * (0.045 * (pt.g - 0.5) + 0.028 * pt.b);
    col = mix(col, vec3(0.93, 0.76, 0.38) * (0.85 + 0.3 * pt.g), pt.a * uMisc.x);
  }

  // The decoration is printed on the paper, under everything else. It takes a little of the
  // paper's grain, as ink printed on it would.
  if (uDecorOn > 0.5 && !bare) {
    vec2 duv = vec2(1.0) / max(uRect.zw, vec2(1.0));
    vec4 d = textureGrad(uDecorT, uv, vec2(duv.x, 0.0), vec2(0.0, duv.y));
    vec3 printed = d.rgb * (1.0 - uTint.a * (0.05 * (pt.g - 0.5)));
    col = col * (1.0 - d.a) + printed;
  }

  // The copybook lies on the paper, under the guides and the ink.
  if (uCopy2.z > 0.0 && !bare) {
    vec2 p = (uv - uCopy.xy) * vec2(1.0, 1.0 / uMisc.z);
    vec2 q = vec2(p.x * uCopy2.x + p.y * uCopy2.y, p.y * uCopy2.x - p.x * uCopy2.y) / uCopy.zw + 0.5;
    // Its edge, a pixel soft (analytical derivative avoids non-uniform fwidth near sheet edge).
    vec2 dqx = vec2(uCopy2.x, -uCopy2.y) / max(uCopy.zw * uRect.z, vec2(1e-4));
    vec2 dqy = vec2(uCopy2.y, uCopy2.x) / max(uCopy.zw * (uRect.w * uMisc.z), vec2(1e-4));
    vec2 fw = abs(dqx) + abs(dqy);
    vec2 e = min(q, 1.0 - q) / max(fw, vec2(1e-6));
    float k = clamp(min(e.x, e.y) + 0.5, 0.0, 1.0) * uCopy2.z;
    vec4 c = textureGrad(uCopyT, q, dqx, dqy);
    col = col * (1.0 - c.a * k) + c.rgb * k;
  }

  // Printed guides sit under the ink.
  float style = uGuide.x * uMisc.w;
  if (style > 0.5) {
    vec2 n = vec2(uGuide.z, uGuide.y); // cols, rows
    vec2 sizePx = uRect.zw;
    vec2 cellPx = uGuideGrid.zw * sizePx;
    vec2 gapPx = uGuideGap.xy * sizePx;
    vec2 pitchPx = cellPx + gapPx;
    vec2 rel = (uv - uGuideGrid.xy) * sizePx;
    float lw = max(0.6, min(cellPx.x, cellPx.y) * 0.006);
    // The cell this point belongs to: the nearest one, so lines at the outer edge and either
    // side of a gap are drawn whole.
    vec2 idx = clamp(floor((rel + gapPx * 0.5) / pitchPx), vec2(0.0), n - 1.0);
    vec2 cp = rel - idx * pitchPx;
    if (all(greaterThanEqual(cp, vec2(-2.0 * lw))) && all(lessThanEqual(cp, cellPx + 2.0 * lw))) {
      vec2 cu = clamp(cp / cellPx, 0.0, 0.9999);
      float border = min(min(abs(cp.x), abs(cellPx.x - cp.x)), min(abs(cp.y), abs(cellPx.y - cp.y)));
      if (any(lessThan(cp, vec2(0.0))) || any(greaterThan(cp, cellPx))) {
        // Outside the cell: only the line itself, not the inside of the cell beyond it.
        vec2 o = max(max(-cp, cp - cellPx), vec2(0.0));
        border = max(border, length(o));
      }
      float line = lineMask(border, lw);
      float inner_ = 0.0;
      float period = max(6.0, cellPx.x * 0.045);
      float dashX = step(0.5, fract(cp.x / period));
      float dashY = step(0.5, fract(cp.y / period));
      if (style > 1.5 && style < 3.5) {
        inner_ = max(inner_, lineMask(abs(cp.x - cellPx.x * 0.5), lw * 0.6) * dashY);
        inner_ = max(inner_, lineMask(abs(cp.y - cellPx.y * 0.5), lw * 0.6) * dashX);
      }
      if (style > 2.5 && style < 3.5) {
        vec2 n1 = normalize(vec2(cellPx.y, -cellPx.x));
        vec2 n2 = normalize(vec2(cellPx.y, cellPx.x));
        float diag = min(abs(dot(cp, n1)), abs(dot(cp - vec2(0.0, cellPx.y), n2)));
        inner_ = max(inner_, lineMask(diag, lw * 0.6) * dashX);
      }
      if (style > 3.5 && style < 4.5) {
        vec2 third = abs(fract(cu * 3.0 + 0.5) - 0.5) * cellPx / 3.0;
        inner_ = max(inner_, lineMask(third.x, lw * 0.6) * dashY);
        inner_ = max(inner_, lineMask(third.y, lw * 0.6) * dashX);
      }
      if (style > 4.5) {
        // 回宫格: a box in the middle, 0.62 of the cell, drawn solid.
        vec2 q = abs(cp - cellPx * 0.5) - cellPx * 0.31;
        float box = length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0);
        inner_ = max(inner_, lineMask(abs(box), lw * 0.7) / 0.6);
      }
      // Lines inside a cell stop at its edge, and do not run on into a gap.
      inner_ *= float(all(greaterThanEqual(cp, vec2(0.0))) && all(lessThanEqual(cp, cellPx)));
      float ga = max(line, inner_ * 0.6) * uGuideColor.a;
      col = mix(col, uGuideColor.rgb, ga);
    }
  }

  // Wet paper turns slightly translucent and darker.
  float wetness = bare ? 0.0 : saturate(wet.a * 1.6);
  col *= 1.0 - 0.07 * wetness;
  // Crisp detail, averaged over the pixel's footprint when shown smaller than stored.
  vec2 ratio = vec2(textureSize(uFine, 0)) / uRect.zw;
  int taps = clamp(int(ceil(max(ratio.x, ratio.y) - 0.25)), 1, 4);
  vec3 fine = vec3(0.0);
  // How much of what was there before the stroke in progress shows through its gold, and how
  // much of the pixel gold covers.
  float under = 1.0, gold = 0.0;
  bool hasFine = all(greaterThanEqual(uv, uFineBounds.xy)) && all(lessThanEqual(uv, uFineBounds.zw));
  bool hasStroke = all(greaterThanEqual(uv, uStrokeBounds.xy)) && all(lessThanEqual(uv, uStrokeBounds.zw));
  if (hasFine || hasStroke) {
    under = 0.0;
    for (int j = 0; j < 4; j++) {
      if (j >= taps) break;
      for (int i = 0; i < 4; i++) {
        if (i >= taps) break;
        vec2 o = (vec2(i, j) + 0.5) / float(taps) - 0.5;
        vec2 q = uv + o / uRect.zw;
        vec4 f = hasFine ? texture(uFine, q) : vec4(0.0);
        vec4 s = hasStroke ? texture(uStroke, q) : vec4(0.0);
        float clear = exp(-s.a);
        fine += f.rgb * clear + s.rgb;
        under += clear;
        gold += 1.0 - exp(-max(0.0, -f.a) - s.a);
      }
    }
    float share = 1.0 / float(taps * taps);
    fine *= share;
    under *= share;
    gold *= share;
  }
  vec3 density = (dry + wet.rgb * 1.12) * under + fine;
  // Ink piles up to an opaque film rather than darkening without limit.
  float peak = max(density.r, max(density.g, density.b));
  density *= peak > 1e-4 ? 3.1 * (1.0 - exp(-peak * 1.6 / 3.1)) / peak : 1.0;
  vec3 through = exp(-density);
  vec3 metal = vec3(0.0);
  if (uGold.x > 0.5) {
    if (gold > 0.002) metal = goldColor(uv, saturate(wet.a * 5.0)) * through;
    if (!bare && gold < 0.98) {
      // The film is thick enough to throw a shadow on the paper beside it.
      vec2 off = GOLD_LIGHT * max(0.022, 1.0 / (uRect.z / uGold.y)) / uGold.yz;
      float beside = 0.5 * (2.0 - exp(-goldFilm(uv + off)) - exp(-goldFilm(uv + off * 0.45)));
      col *= 1.0 - 0.42 * max(0.0, beside - gold);
    }
  }
  col *= through;

  if (bare) {
    // The least see-through cover that gives this colour over white, premultiplied.
    float a = 1.0 - min(col.r, min(col.g, col.b));
    outColor = mix(vec4(max(col - (1.0 - a), 0.0), a), vec4(min(metal, 1.0), 1.0), gold);
    return;
  }
  col = mix(col, metal, gold);

  // Shadow of the hovering brush tip.
  if (uHover.w > 0.0) {
    vec2 d = (uv - uHover.xy) * vec2(uMisc.z, 1.0);
    float rad = 0.012 + 0.03 * uHover.z;
    col *= 1.0 - uHover.w * 0.3 * (1.0 - uHover.z * 0.6) * exp(-dot(d, d) / (rad * rad));
  }

  // Soft light falling across the desk.
  col *= 0.97 + 0.05 * (1.0 - uv.y) - 0.02 * uv.x;
  outColor = vec4(col, 1.0);
}`;

/**
 * 特效：雪. How much ink covers each texel of a coarse grid laid over the sheet, read from the
 * sheet's own layers the way the composite adds them up (see `snow_sense_frag` in Snow.metal).
 */
export const SENSE_FS = HEAD + /* glsl */ `
uniform sampler2D uWet;
uniform sampler2D uDry;
uniform sampler2D uFine;
uniform sampler2D uStroke;
uniform vec2 uGrid;
out vec4 outColor;
void main() {
  float cover = 0.0;
  for (int j = 0; j < 2; j++) {
    for (int i = 0; i < 2; i++) {
      vec2 uv = (gl_FragCoord.xy + (vec2(i, j) - 0.5) * 0.5) / uGrid;
      vec4 f = texture(uFine, uv), s = texture(uStroke, uv);
      vec3 density = texture(uDry, uv).rgb + f.rgb + s.rgb + texture(uWet, uv).rgb * 1.12;
      float peak = max(density.r, max(density.g, density.b));
      peak = 3.1 * (1.0 - exp(-peak * 1.6 / 3.1));
      cover += 1.0 - exp(-peak - max(0.0, -f.a) - s.a);
    }
  }
  outColor = vec4(cover * 0.25);
}`;

/** Puts a kept picture back on the screen, texel for pixel: `uOff` is where its first texel lies. */
export const BLIT_FS = /* glsl */ `#version 300 es
precision highp float;
uniform sampler2D uSrc;
uniform vec2 uOff;
out vec4 outColor;
void main() { outColor = texelFetch(uSrc, ivec2(gl_FragCoord.xy - uOff), 0); }`;
