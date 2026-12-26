#include <metal_stdlib>
using namespace metal;

// SwiftUI colour effects for the desk: walnut boards and the wool felt under the paper.

static float shash(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

static float snoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(shash(i), shash(i + float2(1, 0)), u.x),
               mix(shash(i + float2(0, 1)), shash(i + float2(1, 1)), u.x), u.y);
}

static float sfbm(float2 p) {
    float a = 0.5, s = 0.0;
    for (int i = 0; i < 4; i++) {
        s += a * snoise(p);
        p = p * 2.07 + 13.1;
        a *= 0.5;
    }
    return s / 0.9375;
}

// Timber laid in boards along x: growth rings, fibre, pores, the odd knot, joints and a varnish sheen.
static float3 timber(float2 pos, float3 dark, float3 light, float plankH, float ringFreq, float knots) {
    float plank = floor(pos.y / plankH);
    float shift = shash(float2(plank, 3.0));
    // Boards are butted end to end at staggered joints.
    float boardL = plankH * 6.5;
    float bx = pos.x + shift * boardL;
    float board = floor(bx / boardL);
    float id = shash(float2(plank * 7.0 + 1.0, board));

    float2 q = float2(pos.x * 0.0035 + id * 20.0, pos.y * 0.03 + id * 9.0);
    float warp = sfbm(float2(q.x * 0.8, q.y * 0.35)) * 3.2;

    // A knot bends the grain around itself.
    float2 cell = float2(floor(bx / 760.0), plank);
    float kh = shash(cell + 17.0);
    float2 kc = float2((cell.x + 0.25 + 0.5 * shash(cell + 5.0)) * 760.0, (plank + 0.3 + 0.4 * shash(cell + 9.0)) * plankH);
    float2 kd = (float2(bx, pos.y) - kc) / float2(46.0, 15.0);
    float kr = length(kd);
    float knot = step(1.0 - knots, kh) * exp(-kr * kr * 0.55);
    float phase = (q.y + warp) * ringFreq + knot * (6.0 - kr * 3.0);

    float rings = 0.5 + 0.5 * sin(phase);
    rings = mix(rings, rings * rings, 0.5);
    float fibre = snoise(float2(pos.x * 0.045, pos.y * 2.3 + id * 50.0));
    float fine = snoise(float2(pos.x * 0.3, pos.y * 5.0));
    float tone = 0.55 * rings + 0.3 * fibre + 0.15 * fine;
    float3 c = mix(dark, light, tone) * (0.86 + 0.28 * id);

    // Open pores: short dark dashes along the grain.
    float pore = snoise(float2(pos.x * 0.11, pos.y * 3.4 + 40.0)) * snoise(float2(pos.x * 0.6, pos.y * 1.1));
    c *= 1.0 - 0.3 * smoothstep(0.42, 0.62, pore) * (0.4 + 0.6 * rings);
    // Rays that catch the light across the grain.
    c += light * 0.1 * smoothstep(0.72, 0.9, snoise(float2(pos.x * 0.02 + 9.0, pos.y * 0.5)));
    c = mix(c, dark * 0.45, knot * smoothstep(1.3, 0.2, kr) * 0.9);

    // Joints: a dark gap with the far edge just catching the light.
    float fy = fract(pos.y / plankH) * plankH;
    float seam = min(fy, plankH - fy);
    c *= 0.62 + 0.38 * smoothstep(0.0, 1.8, seam);
    c += light * 0.12 * (1.0 - smoothstep(0.0, 1.5, abs(fy - 2.6)));
    float fx = fract(bx / boardL) * boardL;
    c *= 0.7 + 0.3 * smoothstep(0.0, 1.5, min(fx, boardL - fx));
    return c;
}

// Carbonised bamboo, laminated in narrow strips.
static float3 bamboo(float2 pos, float3 dark, float3 light) {
    float stripH = 46.0;
    float strip = floor(pos.y / stripH);
    float id = shash(float2(strip, 11.0));
    float fy = fract(pos.y / stripH);
    float fibre = snoise(float2(pos.x * 0.012, pos.y * 3.6 + id * 30.0));
    float fine = snoise(float2(pos.x * 0.08, pos.y * 9.0));
    float3 c = mix(dark, light, 0.35 + 0.4 * fibre + 0.2 * fine) * (0.85 + 0.3 * id);
    // Each strip is very slightly crowned.
    c *= 0.93 + 0.1 * sin(fy * 3.14159);
    // Nodes.
    float nodeL = 430.0;
    float nx = fract((pos.x + id * nodeL) / nodeL) * nodeL;
    float wob = (snoise(float2(pos.y * 0.3, strip)) - 0.5) * 3.0;
    float nd = abs(nx - nodeL * 0.5 + wob);
    c *= 1.0 - 0.38 * (1.0 - smoothstep(0.5, 2.6, nd));
    c += light * 0.1 * (1.0 - smoothstep(2.0, 9.0, nd));
    // Dark flecks of the vascular bundles.
    c *= 1.0 - 0.22 * smoothstep(0.6, 0.78, snoise(float2(pos.x * 0.25, pos.y * 6.0 + 3.0)));
    float seam = min(fy, 1.0 - fy) * stripH;
    c *= 0.68 + 0.32 * smoothstep(0.0, 1.4, seam);
    return c;
}

// Honed slate.
static float3 slate(float2 pos, float3 dark, float3 light) {
    float2 q = pos * 0.004;
    float cloud = sfbm(q * 1.3 + sfbm(q * 2.0) * 1.5);
    float layer = sfbm(float2(pos.x * 0.002, pos.y * 0.02) + cloud);
    float3 c = mix(dark, light, 0.25 + 0.5 * cloud + 0.25 * layer);
    // Pale mineral veins.
    float v = abs(sfbm(q * 2.2 + 31.0) - 0.5);
    c += light * 0.35 * (1.0 - smoothstep(0.0, 0.012, v)) * smoothstep(0.35, 0.7, sfbm(q * 0.9 + 4.0));
    // Grit.
    float grit = shash(floor(pos * 1.5));
    c *= 0.94 + 0.1 * grit;
    c += 0.05 * step(0.992, grit);
    return c;
}

// A flat modern finish: matte laminate or lacquer, with only the faintest tooth.
static float3 solid(float2 pos, float3 base) {
    float tooth = shash(floor(pos * 2.0)) - 0.5;
    float drift = sfbm(pos * 0.0025) - 0.5;
    return base * (1.0 + 0.012 * tooth + 0.03 * drift);
}

// Trowelled micro-cement.
static float3 concrete(float2 pos, float3 dark, float3 light) {
    float2 q = pos * 0.0032;
    float cloud = sfbm(q + sfbm(q * 1.7 + 8.0) * 0.9);
    // Long, faint arcs left by the trowel.
    float sweep = sfbm(float2(length(pos - float2(-300.0, 1400.0)) * 0.018, atan2(pos.y - 1400.0, pos.x + 300.0) * 3.0));
    float3 c = mix(dark, light, 0.2 + 0.6 * cloud + 0.2 * sweep);
    float sand = shash(floor(pos * 1.8));
    c *= 0.96 + 0.07 * sand;
    // Pinholes.
    float hole = snoise(pos * 0.35) * snoise(pos * 0.09 + 40.0);
    c *= 1.0 - 0.35 * smoothstep(0.62, 0.7, hole);
    return c;
}

// kind: 0 timber, 1 bamboo, 2 stone, 3 flat colour, 4 concrete. p = board height, ring frequency, sheen, knots.
// A plain function, so the fragment shader at the end of this file can call it too: one made
// stitchable for SwiftUI is not linked into an ordinary pipeline.
static half4 deskTop(float2 pos, half4 color, float2 size, float kind, half4 darkC, half4 lightC, float4 p) {
    float3 dark = float3(darkC.rgb), light = float3(lightC.rgb);
    float3 c;
    if (kind < 0.5) {
        c = timber(pos, dark, light, p.x, p.y, p.w);
    } else if (kind < 1.5) {
        c = bamboo(pos, dark, light);
    } else if (kind < 2.5) {
        c = slate(pos, dark, light);
    } else if (kind < 3.5) {
        c = solid(pos, light);
    } else {
        c = concrete(pos, dark, light);
    }
    // Modern finishes are lit evenly; the old timber tops get the moody corners.
    float mood = kind > 2.5 ? 0.22 : 1.0;
    // Light from a window to the upper left: a broad sheen on the finish, falling away to the corners.
    float2 uv = pos / size;
    float band = (uv.x * 0.8 + uv.y * 0.6 - 0.32) / 0.42;
    float lum = dot(c, float3(0.3, 0.5, 0.2));
    c += p.z * exp(-band * band) * (0.035 + 0.5 * lum) * float3(1.0, 0.96, 0.9);
    float2 v = uv - 0.5;
    c *= 1.0 - 0.55 * mood * dot(v, v);
    c *= 1.0 + mood * (0.05 - 0.14 * uv.y);
    return half4(half3(c), 1.0h) * color.a;
}

[[ stitchable ]] half4 deskSurface(float2 pos, half4 color, float2 size, float kind, half4 darkC, half4 lightC, float4 p) {
    return deskTop(pos, color, size, kind, darkC, lightC, p);
}

static half4 wool(float2 pos, half4 color, float2 size, half4 felt) {
    float fine = shash(floor(pos * 2.0));
    float fibre = snoise(float2(pos.x * 0.9, pos.y * 0.22) + 5.0) * snoise(float2(pos.x * 0.2, pos.y * 0.8) + 11.0);
    float mottle = sfbm(pos * 0.012);
    // Stray hairs lying on the nap.
    float hairs = smoothstep(0.47, 0.5, 0.5 - abs(sfbm(pos * 0.05 + 3.0) - 0.5)) * smoothstep(0.55, 0.8, snoise(pos * 0.02 + 20.0));
    float3 base = float3(felt.rgb);
    float3 c = base * (0.84 + 0.13 * fine + 0.22 * fibre + 0.16 * (mottle - 0.5));
    c += base * 0.07 * hairs;
    // A soft, slightly worn edge.
    float2 e = min(pos, size - pos);
    c *= 0.9 + 0.1 * smoothstep(0.0, 14.0, min(e.x, e.y));
    float2 v = pos / size - 0.5;
    c *= 1.0 - 0.3 * dot(v, v);
    return half4(half3(c), 1.0h) * color.a;
}

[[ stitchable ]] half4 feltWool(float2 pos, half4 color, float2 size, half4 felt) {
    return wool(pos, color, size, felt);
}

// 泥金 swatch: swirled satin gold paste in a small dish, with suspended gold powder glints and
// curved meniscus light, matching how gold ink renders in Inkstone.metal and Paper.metal.
static float3 goldSwatchRamp(float tone) {
    float3 c = mix(float3(0.50f, 0.27f, 0.02f), float3(0.76f, 0.51f, 0.04f), smoothstep(0.0f, 0.36f, tone));
    c = mix(c, float3(0.89f, 0.69f, 0.09f), smoothstep(0.30f, 0.64f, tone));
    c = mix(c, float3(0.98f, 0.85f, 0.20f), smoothstep(0.58f, 0.92f, tone));
    return mix(c, float3(1.0f, 0.97f, 0.66f), smoothstep(0.90f, 1.30f, tone));
}

static float2 goldSwatchTwist(float2 p, float2 o, float turn, float rad) {
    float2 d = p - o;
    float a = turn * exp(-dot(d, d) / (rad * rad));
    float k = cos(a), q = sin(a);
    return o + float2(d.x * k - d.y * q, d.x * q + d.y * k);
}

static float2 goldSwatchWarp(float2 c) {
    float2 sc = c * 0.54f + float2(0.03f, -0.02f);
    float a = 2.8f * dot(sc, sc) - 3.0f * (1.0f - smoothstep(0.06f, 0.56f, length(sc - float2(0.03f, 0.02f))));
    float k = cos(a), q = sin(a);
    float2 p = float2(sc.x * k - sc.y * q, sc.x * q + sc.y * k);
    p = goldSwatchTwist(p, float2(-0.24f, 0.18f), -1.9f, 0.22f);
    p = goldSwatchTwist(p, float2(0.22f, -0.26f), 1.8f, 0.23f);
    p = goldSwatchTwist(p, float2(0.06f, 0.04f), 4.6f, 0.34f);
    p += (float2(snoise(sc * 3.0f + 3.0f), snoise(sc * 3.0f + 17.0f)) - 0.5f) * 0.14f;
    return p;
}

static half4 goldMud(float2 pos, half4 color, float2 size) {
    float2 uv = pos / max(size, float2(1.0f));
    float2 c = uv * 2.0f - 1.0f;
    float r = length(c);
    float2 e = r > 1e-4f ? c / r : float2(0.0f);
    float2 goldLight = float2(-0.6f, -0.8f);

    float2 p = goldSwatchWarp(c);
    float eps = 2.0f / max(size.x * 2.0f, 48.0f);
    float2 px = goldSwatchWarp(c + float2(eps, 0.0f)) - p;
    float2 py = goldSwatchWarp(c + float2(0.0f, eps)) - p;
    float tight = length(float2(abs(px.x) + abs(py.x), abs(px.y) + abs(py.y)));

    float broad = snoise(p * float2(2.3f, 4.2f) + 5.3f);
    float f = fract(broad * 2.5f + p.x * 0.8f);
    float fold = smoothstep(0.0f, 0.15f, f) * (1.0f - smoothstep(0.15f, 0.88f, f));
    float wh = smoothstep(0.35f, 0.75f, snoise(p * 2.7f + 71.0f)) * (1.0f - smoothstep(0.025f, 0.075f, tight));
    float fine = (snoise(p * float2(7.0f, 24.0f) + 11.0f) * 0.6f + snoise(p * float2(14.0f, 48.0f) + 37.0f) * 0.4f - 0.5f)
               * (1.0f - smoothstep(0.012f, 0.045f, tight));
    float silkX = (broad - 0.5f) * 1.15f + (fold - 0.35f) * 0.55f * wh;

    float climb = smoothstep(0.72f, 1.0f, r);
    float w1 = sin(length(c - float2(-0.10f, -0.08f)) * 13.0f - 0.9f) * exp(-r * 1.5f);
    float2 swell = e * (w1 * (1.0f - climb) * 0.075f);
    float2 lean = -swell - e * climb * climb * 0.48f;
    float2 lq = (c + lean * 0.8f - float2(-0.16f, -0.20f)) / 0.48f;
    float lamp = exp(-dot(lq, lq));

    float tone = 0.38f + 0.34f * lamp + 0.74f * dot(lean, goldLight)
               + max(silkX, -0.42f) * (0.50f + 0.25f * lamp)
               + fine * (0.13f + 0.12f * lamp);

    float grain = snoise(uv * 64.0f) * 0.6f + snoise(uv * 128.0f + float2(19.0f, 31.0f)) * 0.4f - 0.5f;
    float2 g = uv * 28.0f;
    float2 cell = floor(g), fuv = fract(g);
    float2 center = float2(0.22f + 0.56f * shash(cell + float2(5.0f, 11.0f)),
                           0.22f + 0.56f * shash(cell + float2(17.0f, 23.0f)));
    float fd = length(fuv - center);
    float spark = smoothstep(0.78f, 0.96f, shash(cell + float2(13.0f, 29.0f)))
                * exp(-fd * fd * 28.0f)
                * smoothstep(0.05f, 0.65f, lamp + dot(lean, goldLight) * 0.65f);
    tone += grain * (0.065f + 0.075f * lamp) + spark * 0.36f;

    float3 col = goldSwatchRamp(tone);

    float across = (r - 0.83f) / 0.052f;
    float lit = dot(e, normalize(float2(0.85f, 0.52f)));
    float window = (1.0f - smoothstep(0.1f, 1.0f, abs(across) + 0.85f * smoothstep(0.98f, 0.84f, lit)))
                 * smoothstep(0.82f, 0.94f, lit);
    float back = exp(-pow((r - 0.90f) / 0.030f, 2.0f))
               * smoothstep(0.48f, 0.92f, dot(e, normalize(float2(-0.84f, -0.54f))));
    col = mix(col, float3(1.0f, 0.985f, 0.85f), max(window * 0.80f, back * 0.44f));

    float rimShade = smoothstep(0.76f, 1.0f, r) * saturate(dot(e, normalize(float2(-0.52f, -0.85f))) * 1.2f);
    col *= float3(1.0f - 0.15f * rimShade, 1.0f - 0.24f * rimShade, 1.0f - 0.30f * rimShade);
    return half4(half3(saturate(col)), 1.0h) * color.a;
}

[[ stitchable ]] half4 goldInkSwatch(float2 pos, half4 color, float2 size) {
    return goldMud(pos, color, size);
}

// The same two surfaces drawn once into a picture, for systems without SwiftUI shader effects
// (before iOS 17). See SurfacePicture.swift.

struct SurfaceVertex {
    float4 position [[position]];
};

struct SurfaceUniforms {
    float2 size;
    float scale;
    float kind;
    float4 dark;
    float4 light;
    float4 p;
};

vertex SurfaceVertex surfaceVertex(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    SurfaceVertex out;
    out.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
    return out;
}

fragment half4 deskSurfaceFragment(SurfaceVertex in [[stage_in]], constant SurfaceUniforms &u [[buffer(0)]]) {
    return deskTop(in.position.xy / u.scale, half4(1.0h), u.size, u.kind, half4(u.dark), half4(u.light), u.p);
}

fragment half4 feltWoolFragment(SurfaceVertex in [[stage_in]], constant SurfaceUniforms &u [[buffer(0)]]) {
    return wool(in.position.xy / u.scale, half4(1.0h), u.size, half4(u.light));
}

fragment half4 goldInkSwatchFragment(SurfaceVertex in [[stage_in]], constant SurfaceUniforms &u [[buffer(0)]]) {
    return goldMud(in.position.xy / u.scale, half4(1.0h), u.size);
}
