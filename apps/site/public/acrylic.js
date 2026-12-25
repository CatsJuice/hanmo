// AirBuild's mark as a piece of smoky acrylic, ray-marched: the flat mark extruded to a slab and
// rounded at every edge, light reflected off the faces and bent through the body, a little more
// for blue than for red, and deepening with the distance it travels inside.
//
// The badge above the headline draws it small, and the honeycomb's stage draws it large, from
// this one block. The host declares `uBg`, the colour the acrylic sits in front of, and `uDark`,
// 1 on a dark page, and calls `acrylic` with a ray in the mark's own space.

export const acrylicShader = /* glsl */ `
float acrylicRoundBox(vec2 p, vec2 b, float r) {
  vec2 q = abs(p) - b + r;
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

float acrylicSmin(float a, float b, float k) {
  float h = clamp(0.5 + 0.5 * (b - a) / k, 0.0, 1.0);
  return mix(b, a, h) - k * h * (1.0 - h);
}

// The mark, in its own 360-unit square with y down: a rounded square at the top left, three
// circles, the middle filled between them, and a rounded square hole through the centre.
float acrylicMark(vec2 p) {
  float square = acrylicRoundBox(p - vec2(90.0), vec2(90.0), 54.0);
  float c1 = length(p - vec2(270.0, 90.0)) - 90.0;
  float c2 = length(p - vec2(270.0, 270.0)) - 90.0;
  float c3 = length(p - vec2(90.0, 270.0)) - 90.0;
  float core = acrylicRoundBox(p - vec2(175.0), vec2(85.0), 0.0);
  float d = acrylicSmin(square, c1, 6.0);
  d = acrylicSmin(d, c2, 6.0);
  d = acrylicSmin(d, c3, 6.0);
  d = acrylicSmin(d, core, 10.0);
  float hole = acrylicRoundBox(p - vec2(180.0), vec2(67.5), 45.0);
  return max(d, -hole);
}

mat3 acrylicTurnY(float a) { float c = cos(a), s = sin(a); return mat3(c, 0.0, -s, 0.0, 1.0, 0.0, s, 0.0, c); }
mat3 acrylicTurnX(float a) { float c = cos(a), s = sin(a); return mat3(1.0, 0.0, 0.0, 0.0, c, s, 0.0, -s, c); }

// The slab, in the mark's own space: 2 wide, y up, its faces toward +z and -z. With
// ACRYLIC_SPHERE defined it is a ball of the same acrylic instead, for a swatch.
float acrylicBody(vec3 p) {
#ifdef ACRYLIC_SPHERE
  return length(p) - 0.94;
#endif
  float d = acrylicMark(vec2(p.x, -p.y) * 180.0 + 180.0) / 180.0;
  const float half_ = 0.15, round_ = 0.07;
  vec2 w = vec2(d + round_, abs(p.z) - half_ + round_);
  return min(max(w.x, w.y), 0.0) + length(max(w, 0.0)) - round_;
}

vec3 acrylicNormal(vec3 p) {
  vec2 e = vec2(0.002, 0.0);
  return normalize(vec3(
    acrylicBody(p + e.xyy) - acrylicBody(p - e.xyy),
    acrylicBody(p + e.yxy) - acrylicBody(p - e.yxy),
    acrylicBody(p + e.yyx) - acrylicBody(p - e.yyx)));
}

// A small studio, in the viewer's space: the background's colour straight behind and above,
// darker off to the sides and below, so the bevels bend dark lines into the edges as glass does;
// a softbox above and strip lights in front give the highlights.
vec3 acrylicStudio(vec3 d) {
  // The lights sit a little up and to the left of straight on, so a face turned to us still
  // catches some of them.
  d = acrylicTurnX(0.22) * acrylicTurnY(-0.3) * d;
  float behind = smoothstep(0.35, 0.95, abs(d.z));
  // On a light background the sides are darker than it; on a dark one, lighter.
  vec3 side = mix(uBg * 0.38, uBg + 0.32, uDark);
  vec3 c = mix(side, uBg, behind) * mix(0.7, 1.04, smoothstep(-0.7, 0.8, d.y));
  float front = smoothstep(-0.2, 0.6, d.z);
  c += vec3(1.0) * smoothstep(0.75, 0.98, d.y) * 0.9;
  c += vec3(1.0) * smoothstep(0.07, 0.0, abs(d.x - 0.45 - d.y * 0.3)) * front * 1.4;
  c += vec3(1.0) * smoothstep(0.05, 0.0, abs(d.x + 0.6)) * front * 0.7;
  return c;
}

// The acrylic as seen along the ray from ro in direction rd, both in the mark's space, marching
// from tStart to tEnd. toView turns the mark's space into the viewer's, where the studio is.
// pixel is how wide a pixel is per unit of distance; 0 leaves the edges hard. Returns the colour
// and how much of the pixel the acrylic covers.
vec4 acrylic(vec3 ro, vec3 rd, mat3 toView, float tStart, float tEnd, float pixel) {
  float t = tStart;
  bool hit = false;
  float nearest = 1e9, nearestT = tStart;
  for (int i = 0; i < 96; i++) {
    float d = acrylicBody(ro + rd * t);
    if (d < nearest) { nearest = d; nearestT = t; }
    if (d < 0.0008) { hit = true; break; }
    t += d * 0.9;
    if (t > tEnd) break;
  }
  float coverage = 1.0;
  if (!hit) {
    // Just missed: shade the closest point, as much of the pixel as it would have covered.
    float reach = pixel * nearestT;
    if (reach <= 0.0 || nearest >= reach) return vec4(0.0);
    coverage = 1.0 - nearest / reach;
    t = nearestT;
  }

  vec3 p = ro + rd * t;
  vec3 n = acrylicNormal(p);
  vec3 viewRd = toView * rd;
  vec3 viewN = toView * n;
  float facing = max(dot(-rd, n), 0.0);
  float fresnel = 0.04 + 0.96 * pow(1.0 - facing, 5.0);
  vec3 reflected = acrylicStudio(reflect(viewRd, viewN));

  // Through the body: in with acrylic's index, across to the far face, out again. Each colour
  // leaves at its own angle, which puts a thin rainbow on the bevels.
  vec3 inside = refract(rd, n, 1.0 / 1.49);
  float s = 0.02;
  vec3 q = p;
  for (int i = 0; i < 48; i++) {
    q = p + inside * s;
    float d = -acrylicBody(q);
    if (d < 0.0008) break;
    s += max(d, 0.004);
  }
  vec3 outN = -acrylicNormal(q);
  vec3 through = vec3(0.0);
  vec3 ior = vec3(1.475, 1.49, 1.51);
  for (int k = 0; k < 3; k++) {
    float eta = k == 0 ? ior.r : (k == 1 ? ior.g : ior.b);
    vec3 leave = refract(inside, outN, eta);
    if (dot(leave, leave) < 0.01) leave = reflect(inside, outN);   // turned back at the face
    vec3 seen = acrylicStudio(toView * leave);
    if (k == 0) through.r = seen.r; else if (k == 1) through.g = seen.g; else through.b = seen.b;
  }
  // A clear smoky grey, deeper the further the light went through it.
  vec3 tint = mix(vec3(0.5, 0.48, 0.45), vec3(0.3, 0.28, 0.24), uDark);
#ifdef ACRYLIC_SPHERE
  // A ball is many times the slab's thickness through the middle: as lightly smoked, it absorbs less.
  tint *= 0.28;
#endif
  through *= exp(-s * tint);
  through += 0.13 * uDark;   // a little frost, so it shows against the dark

  vec3 c = mix(through, reflected, fresnel);
  vec3 light = normalize(vec3(0.5, 0.8, 0.6));
  c += pow(max(dot(reflect(viewRd, viewN), light), 0.0), 120.0) * 1.2;
  c += fresnel * 0.15;
  return vec4(c, coverage);
}
`;
