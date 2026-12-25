#include <metal_stdlib>
using namespace metal;

// A white porcelain inkstone seen from above.
//
//   vel   (RG16F)  velocity of the ink in the pool, uv / second (stable-fluids solver)
//   prs   (R16F)   pressure
//   dye   (RGBA16F) r = streaks carried by the flow (so stirring is visible on dark ink), gb = where
//                  the ink here has come from, as an offset in uv: it winds up the silk of gold ink
//   film  (R16F)   ink left on the porcelain by 逼墨, at a finer grid: a thin layer stays where
//                  it is as a stain, anything thicker runs back down the wall into the pool
//   wave  (RG16F)  r = surface height, g = previous height (ripples)

struct FSOut {
    float4 pos [[position]];
    float2 uv;
};

struct InkU {
    float4 brush;    // tip uv.xy, velocity.xy (uv/s)
    float4 brushB;   // in pool (0/1), pressure, stir radius, dt
    float4 film;     // film level left by the tuft, hover height, brush present, time
    float4 tuft;     // direction.xy (towards the handle), length, root radius
    float4 prev;     // tip uv a frame ago, on the wall (0/1), film texel
    float4 brushInk; // rgb of the handle, ripple impulse
    float4 poolInk;  // pigment strength of the pool, w = 1 for the bowl of clear water
    float4 px;       // view px.xy, sim texel.xy
    float4 wash;     // water bowl: pigment coming off the brush, how fast (0 = nothing)
    float4 sway;     // xy = tilt a shaken vessel pushes the surface towards, per step; zw = how far the
                     // body of liquid has swung to one side
    float4 metal;    // x = 1 for gold ink (泥金): metal to look at, and thicker to stir
};

static constant float RP = 0.60; // edge of the ink
static constant float RI = 0.80; // top of the wall
static constant float RO = 0.95; // outer edge
// How readily the waterline follows the height of the surface at the wall.
static constant float HEAVE = 8.0;

// 泥金: towards the light, across the bowl (y down): the upper left. As in Paper.metal.
static constant float2 GOLD_LIGHT = float2(-0.6, -0.8);

static float ihash(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

static float inoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(ihash(i), ihash(i + float2(1, 0)), u.x),
               mix(ihash(i + float2(0, 1)), ihash(i + float2(1, 1)), u.x), u.y);
}

static float brushFalloff(float2 uv, float2 center, float radius) {
    float2 d = uv - center;
    return exp(-dot(d, d) / (radius * radius));
}

// MARK: Fluid

// How far from the tip the ink is taken along. A big tuft nearly fills the pool, but the ink
// slips in among its hairs: it does not push the whole of it about like a paddle.
static float stirReach(constant InkU &u) { return min(u.brushB.z, 0.065 + 0.27 * u.brushB.z); }

fragment float4 ink_advect(FSOut in [[stage_in]], texture2d<float> vel [[texture(0)]], sampler s [[sampler(0)]],
                           constant InkU &u [[buffer(0)]]) {
    float dt = u.brushB.w;
    float2 v = vel.sample(s, in.uv).xy;
    float2 nv = vel.sample(s, in.uv - v * dt).xy * mix(0.988, 0.972, u.metal.x); // gold is thick and sooner comes to rest
    // The tuft drags the ink around it along, and what it pushes ahead comes back round either
    // side: the curl of a stream function, so nothing piles up and eddies peel off behind.
    float reach = stirReach(u);
    float2 d = in.uv - u.brush.xy;
    float fall = brushFalloff(in.uv, u.brush.xy, reach);
    float across = u.brush.z * d.y - u.brush.w * d.x;
    float2 drag = u.brush.zw + across * 2.0 / (reach * reach) * float2(-d.y, d.x);
    // Between its locks of hair a big tuft lets the ink through.
    float speed = length(u.brush.zw);
    float locks = inoise(float2(across / max(speed, 1e-4) * 46.0, 7.0));
    drag *= 1.0 + 0.6 * (locks - 0.5) * smoothstep(0.08, 0.18, u.brushB.z);
    float hold = saturate(1.6 * fall) * u.brushB.x * smoothstep(0.0, 0.05, speed);
    nv = mix(nv, drag * min(1.0, fall * 1.6), hold * 0.85);
    float r = length(in.uv * 2.0 - 1.0);
    nv *= 1.0 - smoothstep(RP - 0.07, RP, r);
    return float4(nv, 0.0, 1.0);
}

fragment float4 ink_divergence(FSOut in [[stage_in]], texture2d<float> vel [[texture(0)]], sampler s [[sampler(0)]],
                               constant InkU &u [[buffer(0)]]) {
    float2 t = u.px.zw;
    float l = vel.sample(s, in.uv - float2(t.x, 0)).x, r = vel.sample(s, in.uv + float2(t.x, 0)).x;
    float up = vel.sample(s, in.uv - float2(0, t.y)).y, dn = vel.sample(s, in.uv + float2(0, t.y)).y;
    return float4(0.5 * ((r - l) + (dn - up)), 0, 0, 1);
}

fragment float4 ink_jacobi(FSOut in [[stage_in]], texture2d<float> prs [[texture(0)]], texture2d<float> dvg [[texture(1)]],
                           sampler s [[sampler(0)]], constant InkU &u [[buffer(0)]]) {
    float2 t = u.px.zw;
    float sum = prs.sample(s, in.uv - float2(t.x, 0)).r + prs.sample(s, in.uv + float2(t.x, 0)).r
              + prs.sample(s, in.uv - float2(0, t.y)).r + prs.sample(s, in.uv + float2(0, t.y)).r;
    return float4((sum - dvg.sample(s, in.uv).r) * 0.25 * 0.999, 0, 0, 1);
}

fragment float4 ink_project(FSOut in [[stage_in]], texture2d<float> vel [[texture(0)]], texture2d<float> prs [[texture(1)]],
                            sampler s [[sampler(0)]], constant InkU &u [[buffer(0)]]) {
    float2 t = u.px.zw;
    float l = prs.sample(s, in.uv - float2(t.x, 0)).r, r = prs.sample(s, in.uv + float2(t.x, 0)).r;
    float up = prs.sample(s, in.uv - float2(0, t.y)).r, dn = prs.sample(s, in.uv + float2(0, t.y)).r;
    float2 v = vel.sample(s, in.uv).xy - 0.5 * float2(r - l, dn - up);
    return float4(v, 0, 1);
}

fragment float4 ink_dye(FSOut in [[stage_in]], texture2d<float> dye [[texture(0)]], texture2d<float> vel [[texture(1)]],
                        sampler s [[sampler(0)]], constant InkU &u [[buffer(0)]]) {
    float dt = u.brushB.w;
    float2 c = in.uv * 2.0 - 1.0;
    float r = length(c);

    // Streaks ride the flow and slowly dissolve; gold silk offset stays bounded under repeated stirring.
    float2 v = vel.sample(s, in.uv).xy;
    float4 was = dye.sample(s, in.uv - v * dt);
    float streak = was.r;
    float2 from = (was.gb - v * dt) / (1.0 + length(v) * dt * 0.85);
    float fl = length(from);
    if (fl > 1.25) from *= 1.25 / fl;
    streak *= 1.0 - mix(0.35, 0.12, u.metal.x) * dt; // in gold the marks of stirring stay a while
    float speed = length(u.brush.zw);
    float fall = brushFalloff(in.uv, u.brush.xy, stirReach(u) * 0.55) * u.brushB.x;
    float grainy = 0.55 + 0.9 * inoise(in.uv * 90.0 + u.film.w * 3.0);
    // In clear water only ink leaving the brush shows; in the ink it is the stirring itself.
    float source = u.poolInk.w > 0.5 ? u.wash.w * (0.35 + min(speed, 2.0)) * 1.6 : min(speed, 2.0);
    streak = saturate(streak + fall * source * dt * 2.2 * grainy);
    streak *= 1.0 - smoothstep(RP - 0.03, RP + 0.01, r);

    return float4(streak, from, 1);
}

static float segmentDistance(float2 p, float2 a, float2 b) {
    float2 ab = b - a;
    float l2 = dot(ab, ab);
    float along = l2 > 1e-9 ? saturate(dot(p - a, ab) / l2) : 0.0;
    return length(p - a - ab * along);
}

// Seamless angular-radial noise sampled on the unit direction circle so there is no branch cut at ±pi.
static float ringNoise(float2 e, float r, float kAng, float kRad) {
    float z = r * kRad, zi = floor(z), zf = z - zi;
    float u = zf * zf * (3.0 - 2.0 * zf);
    float2 p = e * kAng;
    return mix(inoise(p + float2(zi * 17.3, zi * 31.7)),
               inoise(p + float2((zi + 1.0) * 17.3, (zi + 1.0) * 31.7)), u);
}

// Thickness below which ink clings to the glaze instead of running.
static float filmPin(float2 uv) {
    // Streaked down the slope, the way a drained wash dries.
    float2 c = uv * 2.0 - 1.0;
    float r = length(c);
    float2 e = r > 1e-4 ? c / r : float2(1.0, 0.0);
    float streaks = ringNoise(e, r, 70.0, 5.0) * (0.5 + ringNoise(e, r + 3.5, 19.0, 2.0));
    return 0.012 + 0.05 * streaks + 0.012 * inoise(uv * 60.0);
}

fragment float4 ink_film(FSOut in [[stage_in]], texture2d<float> film [[texture(0)]], sampler s [[sampler(0)]],
                         constant InkU &u [[buffer(0)]]) {
    float dt = u.brushB.w;
    float tx = u.prev.w;
    float2 c = in.uv * 2.0 - 1.0;
    float r = length(c);
    float2 e = r > 1e-4 ? c / r : float2(1.0, 0.0);
    float2 tng = float2(-e.y, e.x);

    // Downhill is towards the pool; the glaze is never perfectly even, so runs wander a little
    // and some lanes are faster than others, which is what gathers a sheet of ink into rivulets.
    float wander = (ringNoise(e, r, 11.0, 18.0) - 0.5) * 1.1;
    float2 down = normalize(-e + tng * wander);
    float slope = 0.06 + 0.94 * (1.0 - smoothstep(RI - 0.05, RI + 0.03, r));
    float lane = 0.35 + 1.5 * pow(ringNoise(e, r + 1.6, 34.0, 2.5), 1.6);

    float pin = filmPin(in.uv);
    float h = film.sample(s, in.uv).r;
    float held = min(h, pin);

    // Ink arriving from uphill. The front of a run is led by the thick ink just behind it.
    float2 up = in.uv - down * tx * 1.5;
    float mHere = max(0.0, h - pin);
    float mUp = max(0.0, film.sample(s, up).r - filmPin(up));
    float m = max(mHere, mUp);
    float speed = slope * lane * (0.006 + 0.22 * m + 0.55 * m * m) * (1.0 - 0.65 * u.metal.x);
    float2 src = in.uv - down * min(speed, 0.6) * dt;
    float arriving = max(0.0, film.sample(s, src).r - filmPin(src));
    // Beads pull their neighbours in sideways (surface tension).
    float side = max(film.sample(s, in.uv + tng * tx * 1.5).r, film.sample(s, in.uv - tng * tx * 1.5).r);
    arriving *= 1.0 - 0.9 * dt * saturate((side - h) * 3.0);
    arriving *= 1.0 - 0.12 * dt;

    // The stain dries off slowly so the stone does not end up black.
    held *= 1.0 - 0.035 * dt;
    float f = held + arriving;

    // The tuft drawn over the porcelain lays down a streaky sheet of ink along its path.
    if (u.prev.z > 0.5 && u.film.x > 0.001) {
        float d = segmentDistance(in.uv, u.prev.xy, u.brush.xy);
        float rad = u.tuft.w * (0.75 + 0.9 * u.brushB.y);
        float2 mv = u.brush.xy - u.prev.xy;
        float2 across = length(mv) > 1e-5 ? float2(-mv.y, mv.x) / length(mv) : tng;
        float lat = dot(in.uv, across);
        float bristle = 0.6 + 0.55 * inoise(float2(lat * 240.0, 3.0)) * (0.6 + 0.8 * inoise(float2(lat * 60.0, 11.0)));
        float edge = 1.0 - smoothstep(rad * 0.7, rad, d + (inoise(in.uv * 120.0) - 0.5) * rad * 0.14);
        // Pressed-out ink piles up along the edges of the tuft.
        float ridge = 1.0 + 0.9 * smoothstep(rad * 0.45, rad * 0.85, d);
        f = max(f, u.film.x * edge * bristle * ridge);
    }
    f = min(f, 1.8);
    // Whatever reaches the pool joins it; nothing clings past the outer lip.
    f *= smoothstep(RP - 0.035, RP - 0.005, r) * (1.0 - smoothstep(RO - 0.03, RO - 0.005, r));
    return float4(f, 0, 0, 1);
}

fragment float4 ink_wave(FSOut in [[stage_in]], texture2d<float> wave [[texture(0)]], sampler s [[sampler(0)]],
                         constant InkU &u [[buffer(0)]]) {
    float2 t = u.px.zw;
    float2 c = in.uv * 2.0 - 1.0;
    float r = length(c);
    float2 e = r > 1e-4 ? c / r : float2(0.0);
    // The wall reflects. A texel beyond it repeats the surface at the wall, so a ripple arrives
    // there at full height and the water rides up and down the porcelain instead of being
    // pinned level at the edge.
    float rc = min(r, RP - 2.0 * t.x);
    float2 p = e * rc * 0.5 + 0.5;
    float2 hc = wave.sample(s, p).rg;
    float lap = wave.sample(s, p - float2(t.x, 0)).r + wave.sample(s, p + float2(t.x, 0)).r
              + wave.sample(s, p - float2(0, t.y)).r + wave.sample(s, p + float2(0, t.y)).r - 4.0 * hc.r;
    float h = hc.r + (hc.r - hc.g) * mix(0.975, 0.9, u.metal.x) + 0.23 * lap;
    h += brushFalloff(p, u.brush.xy, u.brushB.z * 0.5) * u.brushInk.w * (1.0 - 0.4 * u.metal.x);
    h *= mix(0.996, 0.965, u.metal.x);
    // A shaken vessel throws the liquid to one side: the whole surface is pushed towards a
    // tilt, smoothly, so it sloshes as one body rather than in fronts off the wall.
    h += dot(p * 2.0 - 1.0, u.sway.xy);
    return float4(h, hc.r, 0, 1);
}

// MARK: Picture

static float capsuleSD(float2 p, float2 a, float2 b, float ra, float rb) {
    float2 ba = b - a;
    float h = length(ba);
    if (h <= abs(rb - ra) + 1e-4) {
        return rb >= ra ? length(p - b) - rb : length(p - a) - ra;
    }
    float2 ax = ba / h;
    float2 q = float2(abs(dot(p - a, float2(-ax.y, ax.x))), dot(p - a, ax));
    float bb = (ra - rb) / h;
    float aa = sqrt(1.0 - bb * bb);
    float k = dot(q, float2(-bb, aa));
    if (k < 0.0) return length(q) - ra;
    if (k > aa * h) return length(q - float2(0.0, h)) - rb;
    return dot(q, float2(aa, bb)) - ra;
}

// Premultiplied "source over".
static float4 over(float4 dst, float3 rgb, float a) {
    return float4(rgb * a + dst.rgb * (1.0 - a), a + dst.a * (1.0 - a));
}

// Gold lying in the bowl, after a photograph: burnt orange where it turns from the light, clear
// yellow where it faces it.
static float3 goldPool(float tone) {
  float3 c = mix(float3(0.60, 0.30, 0.0), float3(0.76, 0.47, 0.0), smoothstep(0.0, 0.35, tone));
  c = mix(c, float3(0.87, 0.65, 0.01), smoothstep(0.28, 0.62, tone));
  c = mix(c, float3(0.97, 0.83, 0.04), smoothstep(0.58, 0.92, tone));
  return mix(c, float3(1.0, 0.95, 0.50), smoothstep(0.92, 1.3, tone));
}
static float2 goldTwist(float2 p, float2 o, float turn, float size) {
  float2 d = p - o;
  float a = turn * exp(-dot(d, d) / (size * size));
  float k = cos(a), q = sin(a);
  return o + float2(d.x * k - d.y * q, d.x * q + d.y * k);
}
// The silk of a pool that has been stirred and left: flakes lie along the way the brush last
// drove them, so plain blots are wound up by a few eddies. x = the bands, y = the hair-fine
// streaks in them, both about -0.5...0.5.
static float2 goldSilk(float2 c) {
  // Left as after a few turns of the brush: the middle went round, the rim stayed behind.
  float a = 3.0 * dot(c, c) - 3.4 * (1.0 - smoothstep(0.06, 0.56, length(c - float2(0.03, 0.02)))), k = cos(a), q = sin(a);
  float2 p = float2(c.x * k - c.y * q, c.x * q + c.y * k);
  p = goldTwist(p, float2(-0.26, 0.20), -2.0, 0.20);
  p = goldTwist(p, float2(0.24, -0.30), 1.9, 0.22);
  p = goldTwist(p, float2(0.07, 0.05), 6.2, 0.33);
  p += (float2(inoise(c * 3.0 + 3.0), inoise(c * 3.0 + 17.0)) - 0.5) * 0.16;
  float broad = inoise(p * float2(2.3, 4.2) + 5.3);
  float f = fract(broad * 2.6 + p.x * 0.8);
  float fold = smoothstep(0.0, 0.13, f) * (1.0 - smoothstep(0.13, 0.9, f));
  float where = smoothstep(0.35, 0.75, inoise(p * 2.7 + 71.0));
  float fine = inoise(p * float2(7.0, 26.0) + 11.0) * 0.6 + inoise(p * float2(15.0, 60.0) + 37.0) * 0.4 - 0.5;
  // Wound tighter than the pixels, they are just a sheen.
  float tight = length(fwidth(p));
  fine *= 1.0 - smoothstep(0.015, 0.05, tight);
  where *= 1.0 - smoothstep(0.03, 0.08, tight);
  return float2((broad - 0.5) * 1.15 + (fold - 0.35) * 0.55 * where, fine);
}

fragment float4 ink_render(FSOut in [[stage_in]],
                           texture2d<float> dye [[texture(0)]],
                           texture2d<float> wave [[texture(1)]],
                           texture2d<float> prs [[texture(2)]],
                           texture2d<float> filmTex [[texture(3)]],
                           sampler s [[sampler(0)]],
                           constant InkU &u [[buffer(0)]]) {
    float2 uv = in.uv;
    float2 c = uv * 2.0 - 1.0;
    float r = length(c);
    float2 e = r > 1e-4 ? c / r : float2(0.0);
    float aa = 2.5 / u.px.x;
    float3 L = normalize(float3(-0.45, -0.6, 0.66));

    // Shadow on the desk.
    // It has to die away inside the view, or its lower edge is cut off straight.
    float sr = length(c - float2(0.008, 0.018));
    float4 outc = float4(0.0, 0.0, 0.0, 0.42 * (1.0 - smoothstep(RO - 0.08, RO + 0.03, sr)));

    // Ink left on the porcelain.
    float ft = u.prev.w;
    float film = filmTex.sample(s, uv).r;
    float2 gf = float2(filmTex.sample(s, uv + float2(ft, 0)).r - filmTex.sample(s, uv - float2(ft, 0)).r,
                       filmTex.sample(s, uv + float2(0, ft)).r - filmTex.sample(s, uv - float2(0, ft)).r);
    float wetFilm = smoothstep(0.1, 0.3, film);

    // Porcelain: flat rim, rounded lip, wall sloping into the well.
    float wall = smoothstep(RP - 0.03, RP + 0.04, r) * (1.0 - smoothstep(RI - 0.05, RI + 0.02, r));
    float lip = smoothstep(RO - 0.075, RO, r);
    float3 n = normalize(float3(-e * wall * 0.95 + e * lip * 1.2, 1.0));
    float ndl = saturate(dot(n, L));
    float3 porcelain = float3(0.985, 0.98, 0.965) * (0.56 + 0.62 * ndl);
    float3 H = normalize(L + float3(0.0, 0.0, 1.0));
    porcelain += pow(saturate(dot(n, H)), 48.0) * 0.3 * (wall + lip);
    porcelain *= 1.0 - 0.06 * smoothstep(RI - 0.01, RI + 0.004, r) * (1.0 - smoothstep(RI + 0.004, RI + 0.03, r));

    float streak = dye.sample(s, uv).r;

    // Where the surface stands high at the wall the liquid has climbed the slope a little, and
    // where it is low the porcelain shows. Every pixel out along a radius reads the same stretch
    // of the edge, so the waterline stays one clean curve, and it eases off rather than stopping
    // dead when the stirring gets rough.
    float2 t = u.px.zw;
    float2 edge = e * (RP - 3.0 * t.x) * 0.5 + 0.5;
    float2 along = float2(-e.y, e.x) * t.x * 1.5;
    float he = (wave.sample(s, edge + along).r + wave.sample(s, edge - along).r) * 0.5 * HEAVE;
    // The liquid swung to one side stands up the wall there and draws back opposite.
    he += dot(e, u.sway.zw);
    float rp = RP + 0.032 * he / (1.0 + abs(he));
    float hl = wave.sample(s, uv - float2(t.x, 0)).r, hr = wave.sample(s, uv + float2(t.x, 0)).r;
    float hu = wave.sample(s, uv - float2(0, t.y)).r, hd = wave.sample(s, uv + float2(0, t.y)).r;

    // Ink is thin where it climbs the wall and opaque in the well.
    float depth = 1.0 - smoothstep(rp - 0.11, rp + 0.012, r);
    float liquid = 1.0 - smoothstep(rp - 0.004, rp + 0.012, r);
    // A film dries darkest along its edges, and a standing bead is nearly opaque.
    float rimDark = saturate(length(gf) * 5.0) * (1.0 - wetFilm);
    float thick = depth * 8.0 + (film * 3.2 + rimDark * 0.3 + wetFilm * film * 4.0) * (1.0 - liquid);
    bool water = u.poolInk.w > 0.5;
    if (water) {
        // Shallow water over white porcelain: what tints it is the ink washed into it, and the
        // wisps still curling off the brush.
        thick = depth * (0.9 + 0.5 * smoothstep(rp, 0.0, r));
        porcelain *= mix(float3(1.0), float3(0.90, 0.955, 0.965), depth);
        // A cobalt line round the rim tells the bowl from the inkstone.
        float line = exp(-pow((r - 0.875) / 0.007, 2.0));
        porcelain = mix(porcelain, float3(0.16, 0.3, 0.58) * (0.6 + 0.5 * ndl), line * 0.85);
    }
    float3 col = porcelain * exp(-u.poolInk.rgb * thick);
    if (water) col *= exp(-u.wash.rgb * streak * 1.6 * depth);
    // Wet ink on the wall is glossy: beads and runs catch the light on their shoulders.
    float3 nf = normalize(float3(n.xy - gf * 1.6 * wetFilm, n.z));
    float gloss = pow(saturate(dot(nf, H)), 110.0) * 0.4 + pow(saturate(dot(nf, H)), 10.0) * 0.035;
    col += gloss * wetFilm * (1.0 - liquid);

    // Liquid surface: ripples and the pressure of the stirred flow bend what it mirrors.
    float2 gh = float2(hr - hl, hd - hu);
    float2 gp = float2(prs.sample(s, uv + float2(t.x, 0)).r - prs.sample(s, uv - float2(t.x, 0)).r,
                       prs.sample(s, uv + float2(0, t.y)).r - prs.sample(s, uv - float2(0, t.y)).r);
    float2 gs = float2(dye.sample(s, uv + float2(t.x, 0)).r - dye.sample(s, uv - float2(t.x, 0)).r,
                       dye.sample(s, uv + float2(0, t.y)).r - dye.sample(s, uv - float2(0, t.y)).r);
    float2 slope = gh * 2.2 + gp * 9.0 + gs * 0.25 + u.sway.zw * 0.03;
    float3 ns = normalize(float3(-slope, 1.0));

    // The room above: a soft pool of daylight from the upper left that falls off smoothly,
    // a dimmer bounce opposite, and a faint gradient of ceiling. No hard shapes.
    float2 q = ns.xy * 2.4 + c * 0.55;
    float2 ql = q - float2(-0.15, -0.17);
    ql = float2(ql.x * 0.82 + ql.y * 0.57, -ql.x * 0.57 + ql.y * 0.82) / float2(0.20, 0.085);
    float dl = dot(ql, ql);
    float light = (1.0 - smoothstep(0.2, 1.9, dl)) * 0.16 + exp(-dl * 1.6) * 0.07 + exp(-dl * 0.25) * 0.05;
    float2 qb = (q - float2(0.2, 0.22)) / float2(0.16, 0.07);
    float bounce = exp(-dot(qb, qb) * 1.2) * 0.035;
    float sky = 0.028 + 0.045 * saturate(0.5 - 0.5 * (c.y + ns.y * 3.0));
    float glint = pow(saturate(dot(ns, H)), 90.0) * 0.5;
    float3 warm = float3(1.0, 0.975, 0.93);

    // The brush mirrored in the ink: seen from straight above, the image lies under the brush.
    float mirror = 0.0, shade = 0.0;
    float3 mirrorTint = float3(0.0);
    float ring = 0.0;
    if (u.film.z > 0.5) {
        float hgt = u.film.y;
        float2 wob = ns.xy * (0.05 + 0.1 * hgt);
        float2 p = uv + wob;
        float2 dir = u.tuft.xy;
        float2 tip = u.brush.xy;
        float2 root = tip + dir * u.tuft.z;
        float rr = u.tuft.w;
        float soft = 0.006 + 0.05 * hgt;
        float sdt = capsuleSD(p, tip, root, 0.003, rr);
        float sdh = capsuleSD(p, root, root + dir * 1.2, rr * 0.82, rr * 0.82);
        float away = saturate(dot(p - tip, dir) / 0.55);
        float fade = (1.0 - away) * (1.0 - away) / (1.0 + 5.0 * hgt);
        float tuftA = (1.0 - smoothstep(-soft, soft, sdt)) * fade;
        float handleA = (1.0 - smoothstep(-soft, soft, sdh)) * fade * (1.0 - tuftA);
        // A dark tuft blocks the light it would have mirrored; the pale handle shows faintly.
        mirror = tuftA * 0.75 + handleA * 0.35;
        // Gold is too dull to mirror it: the brush only shades it softly, and the point, under the
        // paste, not at all.
        shade = (1.0 - smoothstep(-0.03, 0.06, capsuleSD(uv - float2(0.012, 0.016), tip, root, 0.003, rr))) * fade
                    * smoothstep(0.02, 0.16, dot(uv - tip, dir));
        float lat = dot(p - tip, float2(-dir.y, dir.x)) / max(rr, 1e-3);
        mirrorTint = u.brushInk.rgb * handleA * 0.13 * (1.0 - 0.5 * lat * lat);
        // Where the hairs break the surface the ink climbs them a little.
        float touching = (1.0 - smoothstep(0.0, 0.05, hgt)) * u.brushB.x;
        float dr = length(uv - tip) - (0.012 + rr * 0.45 * u.brushB.y);
        ring = exp(-dr * dr / 0.00003) * 0.16 * touching;
    }

    float3 swirl = water ? float3(0.0) : mix(float3(0.42, 0.42, 0.44), exp(-u.poolInk.rgb * 0.35), 0.5) * streak * 0.22;
    float3 reflected = warm * (light + bounce) * (1.0 - mirror) + sky * (1.0 - 0.6 * mirror) + mirrorTint + glint + ring;
    col += liquid * (reflected + swirl * (0.4 + 0.6 * depth));
    // Meniscus: a thin bright line where the ink climbs the porcelain, on the side facing the light.
    float men = exp(-pow((r - rp) / 0.007, 2.0));
    col += men * (0.05 + 0.13 * saturate(-dot(e, L.xy) * 1.4));

    if (u.metal.x > 0.5) {
        // 泥金: a film of metal powder rather than a dye.
        float cover = 1.0 - exp(-(depth * 9.0 + film * 7.0 * (1.0 - liquid)));
        // Steep ripples are held back, or the whole pool turns to glare and black.
        float2 swell = slope * 1.5 + gs * 2.2;
        swell *= 0.42 / (0.42 + length(swell));
        // At rest it is a level mirror, dull like satin, that climbs the porcelain at the edge.
        float climb = smoothstep(rp - 0.09, rp, r);
        float2 lean = -swell - e * climb * climb * 0.5;
        float2 lq = (c + lean * 0.8 - float2(-0.12, -0.16)) / 0.42;
        float lamp = exp(-dot(lq, lq));
        float2 silk = goldSilk(c + dye.sample(s, uv).gb * 2.0);
        float still = 0.37 + 0.32 * lamp + 0.75 * dot(lean, GOLD_LIGHT) + max(silk.x, -0.42) * (0.50 + 0.25 * lamp)
                    + silk.y * (0.12 + 0.12 * lamp) + 0.12 * streak;
        float2 wallN = n.xy * 0.5 - gf * 2.4;
        float tone = mix(0.50 + 0.8 * dot(wallN, GOLD_LIGHT), still, liquid);
        // The powder is too fine to see grain by grain.
        tone += (inoise(uv * 260.0) - 0.5) * (0.04 + 0.07 * lamp * liquid);
        float3 metal = goldPool(tone);
        // The window, stretched thin where the surface curves up to the wall; stirring breaks it.
        float across = (r - (rp - 0.075) - swell.x * 0.12) / 0.034;
        float lit = dot(e, normalize(float2(0.86, 0.5)) + swell * 0.6);
        float window = (1.0 - smoothstep(0.1, 1.0, abs(across) + 0.8 * smoothstep(0.99, 0.90, lit))) * smoothstep(0.90, 0.95, lit);
        float back = exp(-pow((r - (rp - 0.035)) / 0.012, 2.0)) * smoothstep(0.55, 0.95, dot(e, normalize(float2(-0.92, 0.4))));
        metal = mix(metal, float3(1.0, 0.985, 0.86), liquid * (1.0 - shade) * max(window * 0.9, back * 0.6));
        metal *= float3(1.0) - float3(0.14, 0.22, 0.30) * shade * liquid;
        metal += liquid * (glint * 0.3 + ring) + gloss * wetFilm * (1.0 - liquid);
        // The wall shades the ink under it.
        metal *= float3(1.0) - float3(0.2, 0.34, 0.4) * liquid * smoothstep(rp - 0.12, rp, r) * saturate(dot(e, L.xy) * 1.3);
        // and is lit by it in turn.
        porcelain *= mix(float3(1.0), float3(1.0, 0.90, 0.70), 0.8 * (1.0 - smoothstep(RP, RI + 0.02, r)));
        col = mix(porcelain, metal, cover);
    }

    float body = 1.0 - smoothstep(RO - aa, RO + aa, r);
    outc = over(outc, col, body);
    return outc;
}
