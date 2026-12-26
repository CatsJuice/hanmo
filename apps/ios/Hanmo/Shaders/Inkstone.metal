#include <metal_stdlib>
using namespace metal;

// A white porcelain inkstone seen from above.
//
//   vel   (RG16F)    velocity of the ink in the pool, uv / second (stable-fluids solver)
//   prs   (R16F)     pressure
//   dye   (RGBA16F)  r = streaks carried by the flow (so stirring is visible on dark ink), gb = where
//                    the ink here has come from, as an offset in uv: it winds up the silk of gold ink
//   film  (R16F)     ink left on the porcelain by 逼墨, at a finer grid: a thin layer stays where
//                    it is as a stain, anything thicker runs back down the wall into the pool
//   wave  (RG16F)    r = surface height, g = previous height (ripples)
//   surf  (RGBA16F)  xy = prefiltered isotropic surface slope, z = wave height, w = dye streak
//   silk  (RG16F)    static mipmapped LUT of goldSilk over [-3.2, 3.2]^2, baked once
//   grain (R8Unorm)  static tileable value-noise LUT, baked once
//   base  (RGBA16F)  static porcelain bowl, rim lighting and drop shadow at drawable resolution

struct FSOut {
    float4 pos [[position]];
    float2 uv;
};

struct InkU {
    float4 brush;     // tip uv.xy, velocity.xy (uv/s)
    float4 brushB;    // in pool (0/1), pressure, stir radius, dt
    float4 film;      // film level left by the tuft, hover height, brush present, time
    float4 tuft;      // direction.xy (towards the handle), length, root radius
    float4 prev;      // tip uv a step ago on the wall, on the wall (0/1), film texel
    float4 brushInk;  // rgb of the handle, ripple impulse
    float4 poolInk;   // pigment strength of the pool, w = 1 for the bowl of clear water
    float4 px;        // view px.xy, sim texel.xy
    float4 wash;      // water bowl: pigment coming off the brush, how fast (0 = nothing)
    float4 sway;      // xy = tilt a shaken vessel pushes the surface towards, per step; zw = body swing
    float4 metal;     // x = 1 for gold ink (泥金), y = surf interp alpha, z = dye interp alpha, w = wall stained
    float4 prevPool;  // xy = tip uv a step ago in the pool, z = valid (0/1), w = run dye in project_dye (0/1)
};

static constant float RP = 0.60f; // edge of the ink
static constant float RI = 0.80f; // top of the wall
static constant float RO = 0.95f; // outer edge
// How readily the waterline follows the height of the surface at the wall.
static constant float HEAVE = 8.0f;
// Active sub-grid [POOL_ORIGIN ..< POOL_ORIGIN + POOL_SIZE) on the 192x192 textures: covers |c| <= 0.745.
static constant uint POOL_ORIGIN = 24u;

// 泥金: towards the light, across the bowl (y down): the upper left. As in Paper.metal.
static constant half2 GOLD_LIGHT_H = half2(-0.6h, -0.8h);

static float ihash(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031f);
    p3 += dot(p3, p3.yzx + 33.33f);
    return fract((p3.x + p3.y) * p3.z);
}

static float inoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    float2 u = f * f * (3.0f - 2.0f * f);
    return mix(mix(ihash(i), ihash(i + float2(1, 0)), u.x),
               mix(ihash(i + float2(0, 1)), ihash(i + float2(1, 1)), u.x), u.y);
}

// Periodic value noise with integer period `per` so baked grain tiles with zero seam.
static float pnoise(float2 p, float per) {
    float2 i = floor(p), f = fract(p);
    float2 i0 = i - floor(i / per) * per;
    float2 i1 = i0 + 1.0f - step(per - 0.5f, i0) * per;
    float2 u = f * f * (3.0f - 2.0f * f);
    return mix(mix(ihash(i0), ihash(float2(i1.x, i0.y)), u.x),
               mix(ihash(float2(i0.x, i1.y)), ihash(i1), u.x), u.y);
}

static float2 closestOnSegment(float2 p, float2 a, float2 b) {
    float2 ab = b - a;
    float l2 = dot(ab, ab);
    float t = l2 > 1e-9f ? saturate(dot(p - a, ab) / l2) : 0.0f;
    return a + ab * t;
}

static float segmentDistance(float2 p, float2 a, float2 b) {
    return length(p - closestOnSegment(p, a, b));
}

static float brushFalloff(float2 uv, float2 center, float radius) {
    float2 d = uv - center;
    return exp(-dot(d, d) / (radius * radius));
}

static float4 over(float4 dst, float3 rgb, float a) {
    return float4(rgb * a + dst.rgb * (1.0f - a), a + dst.a * (1.0f - a));
}

// MARK: Static Bakes (run once)

static float2 goldTwist(float2 p, float2 o, float turn, float size) {
    float2 d = p - o;
    float a = turn * exp(-dot(d, d) / (size * size));
    float k = cos(a), q = sin(a);
    return o + float2(d.x * k - d.y * q, d.x * q + d.y * k);
}

// Baked once into a mipmapped 1024x1024 RG16F texture over q in [-3.2, 3.2]^2.
// Hardware trilinear mipmapping then replaces all 6 noises, 4 sin/cos, 3 exp and fwidth per pixel.
fragment float4 ink_silk_bake(FSOut in [[stage_in]]) {
    float2 c = (in.uv - 0.5f) * 6.4f;
    float a = 3.0f * dot(c, c) - 3.4f * (1.0f - smoothstep(0.06f, 0.56f, length(c - float2(0.03f, 0.02f))));
    float k = cos(a), q = sin(a);
    float2 p = float2(c.x * k - c.y * q, c.x * q + c.y * k);
    p = goldTwist(p, float2(-0.26f, 0.20f), -2.0f, 0.20f);
    p = goldTwist(p, float2(0.24f, -0.30f), 1.9f, 0.22f);
    p = goldTwist(p, float2(0.07f, 0.05f), 6.2f, 0.33f);
    p += (float2(inoise(c * 3.0f + 3.0f), inoise(c * 3.0f + 17.0f)) - 0.5f) * 0.16f;
    float broad = inoise(p * float2(2.3f, 4.2f) + 5.3f);
    float f = fract(broad * 2.6f + p.x * 0.8f);
    float fold = smoothstep(0.0f, 0.13f, f) * (1.0f - smoothstep(0.13f, 0.9f, f));
    float where = smoothstep(0.35f, 0.75f, inoise(p * 2.7f + 71.0f));
    float fine = inoise(p * float2(7.0f, 26.0f) + 11.0f) * 0.6f + inoise(p * float2(15.0f, 60.0f) + 37.0f) * 0.4f - 0.5f;
    float tight = length(fwidth(p));
    fine *= 1.0f - smoothstep(0.015f, 0.05f, tight);
    where *= 1.0f - smoothstep(0.03f, 0.08f, tight);
    return float4((broad - 0.5f) * 1.15f + (fold - 0.35f) * 0.55f * where, fine, 0.0f, 1.0f);
}

fragment float4 ink_grain_bake(FSOut in [[stage_in]]) {
    float g = pnoise(in.uv * 64.0f, 64.0f);
    return float4(g, 0.0f, 0.0f, 1.0f);
}

// Static porcelain bowl, rim lighting, cobalt water line / gold wall bounce, and drop shadow.
// For r < RO - aa, body == 1 so rgb holds the exact untinted porcelain colour and a == 1.
fragment float4 ink_base_bake(FSOut in [[stage_in]], constant InkU &u [[buffer(0)]]) {
    float2 uv = in.uv;
    float2 c = uv * 2.0f - 1.0f;
    float r = length(c);
    float aa = 2.5f / u.px.x;
    float sr = length(c - float2(0.008f, 0.018f));
    if (sr > RO + 0.03f && r > RO + aa) return float4(0.0f);

    float2 e = r > 1e-4f ? c / r : float2(0.0f);
    float3 L = normalize(float3(-0.45f, -0.6f, 0.66f));
    float4 outc = float4(0.0f, 0.0f, 0.0f, 0.42f * (1.0f - smoothstep(RO - 0.08f, RO + 0.03f, sr)));

    float wall = smoothstep(RP - 0.03f, RP + 0.04f, r) * (1.0f - smoothstep(RI - 0.05f, RI + 0.02f, r));
    float lip = smoothstep(RO - 0.075f, RO, r);
    float3 n = normalize(float3(-e * wall * 0.95f + e * lip * 1.2f, 1.0f));
    float ndl = saturate(dot(n, L));
    float3 porcelain = float3(0.985f, 0.98f, 0.965f) * (0.56f + 0.62f * ndl);
    float3 H = normalize(L + float3(0.0f, 0.0f, 1.0f));
    porcelain += pow(saturate(dot(n, H)), 48.0f) * 0.3f * (wall + lip);
    porcelain *= 1.0f - 0.06f * smoothstep(RI - 0.01f, RI + 0.004f, r) * (1.0f - smoothstep(RI + 0.004f, RI + 0.03f, r));

    if (u.poolInk.w > 0.5f) {
        float line = exp(-pow((r - 0.875f) / 0.007f, 2.0f));
        porcelain = mix(porcelain, float3(0.16f, 0.3f, 0.58f) * (0.6f + 0.5f * ndl), line * 0.85f);
    } else if (u.metal.x > 0.5f) {
        porcelain *= mix(float3(1.0f), float3(1.0f, 0.90f, 0.70f), 0.8f * (1.0f - smoothstep(RP, RI + 0.02f, r)));
    }

    float body = 1.0f - smoothstep(RO - aa, RO + aa, r);
    return over(outc, porcelain, body);
}

// MARK: Fluid & Wave Simulation (Single Compute Encoder)

static float stirReach(constant InkU &u) { return min(u.brushB.z, 0.065f + 0.27f * u.brushB.z); }

kernel void ink_advect_cs(texture2d<float, access::sample> velIn [[texture(0)]],
                          texture2d<float, access::write> velOut [[texture(1)]],
                          texture2d<float, access::sample> grainTex [[texture(2)]],
                          sampler s [[sampler(0)]],
                          sampler repSmp [[sampler(1)]],
                          constant InkU &u [[buffer(0)]],
                          uint2 tid [[thread_position_in_grid]]) {
    uint2 gid = tid + POOL_ORIGIN;
    float2 uv = (float2(gid) + 0.5f) * u.px.zw;
    float dt = u.brushB.w;
    float2 v = velIn.sample(s, uv, level(0.0f)).xy;
    float2 nv = velIn.sample(s, uv - v * dt, level(0.0f)).xy * mix(0.988f, 0.972f, u.metal.x);

    float reach = stirReach(u);
    float2 center = u.prevPool.z > 0.5f ? closestOnSegment(uv, u.prevPool.xy, u.brush.xy) : u.brush.xy;
    float2 d = uv - center;
    float fall = exp(-dot(d, d) / (reach * reach));
    float across = u.brush.z * d.y - u.brush.w * d.x;
    float2 drag = u.brush.zw + across * (2.0f / (reach * reach)) * float2(-d.y, d.x);
    // Hair locks lie across the physical tuft axis rather than spinning with velocity jitter.
    float tuftAcross = dot(d, float2(-u.tuft.y, u.tuft.x));
    float locks = grainTex.sample(repSmp, float2(tuftAcross * 0.72f, 0.11f), level(0.0f)).r;
    drag *= 1.0f + 0.55f * (locks - 0.5f) * smoothstep(0.08f, 0.18f, u.brushB.z);
    float speed = length(u.brush.zw);
    float hold = saturate(1.6f * fall) * u.brushB.x * smoothstep(0.0f, 0.05f, speed);
    nv = mix(nv, drag * min(1.0f, fall * 1.6f), hold * 0.85f);
    float r = length(uv * 2.0f - 1.0f);
    nv *= 1.0f - smoothstep(RP - 0.07f, RP, r);
    velOut.write(float4(nv, 0.0f, 1.0f), gid);
}

kernel void ink_divergence_cs(texture2d<float, access::read> vel [[texture(0)]],
                              texture2d<float, access::write> dvg [[texture(1)]],
                              uint2 tid [[thread_position_in_grid]]) {
    uint2 gid = tid + POOL_ORIGIN;
    float l = vel.read(gid - uint2(1, 0)).x, r = vel.read(gid + uint2(1, 0)).x;
    float up = vel.read(gid - uint2(0, 1)).y, dn = vel.read(gid + uint2(0, 1)).y;
    dvg.write(float4(0.5f * ((r - l) + (dn - up)), 0.0f, 0.0f, 1.0f), gid);
}

// 2 full Red-Black SOR sweeps (4 half-sweeps) fused in on-chip SRAM per dispatch, with zero inner loops.
kernel void ink_jacobi4_cs(texture2d<float, access::read> prsIn [[texture(0)]],
                           texture2d<float, access::read> dvg [[texture(1)]],
                           texture2d<float, access::write> prsOut [[texture(2)]],
                           uint2 tgid [[threadgroup_position_in_grid]],
                           uint2 lid [[thread_position_in_threadgroup]]) {
    threadgroup float sp[24][24];
    threadgroup float sd[24][24];

    uint2 base = uint2(POOL_ORIGIN) + tgid * 16u;
    int2 haloOrigin = int2(base) - 4;
    uint lidx = lid.y * 16u + lid.x;

    for (uint i = lidx; i < 576u; i += 256u) {
        uint lx = i % 24u, ly = i / 24u;
        uint2 gp = uint2(haloOrigin + int2(lx, ly));
        sp[ly][lx] = prsIn.read(gp).r;
        sd[ly][lx] = dvg.read(gp).r;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    // Sweep 1 Red: (lx + ly) even in [1..22]^2 (242 cells).
    if (lidx < 242u) {
        uint ly = 1u + (lidx / 11u);
        uint lx = 1u + (lidx % 11u) * 2u + ((ly + 1u) & 1u);
        float gs = (sp[ly][lx - 1u] + sp[ly][lx + 1u] + sp[ly - 1u][lx] + sp[ly + 1u][lx] - sd[ly][lx]) * (0.25f * 0.999f);
        sp[ly][lx] += 1.45f * (gs - sp[ly][lx]);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    // Sweep 1 Black: (lx + ly) odd in [2..21]^2 (200 cells).
    if (lidx < 200u) {
        uint ly = 2u + (lidx / 10u);
        uint lx = 2u + (lidx % 10u) * 2u + ((ly + 1u) & 1u);
        float gs = (sp[ly][lx - 1u] + sp[ly][lx + 1u] + sp[ly - 1u][lx] + sp[ly + 1u][lx] - sd[ly][lx]) * (0.25f * 0.999f);
        sp[ly][lx] += 1.45f * (gs - sp[ly][lx]);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    // Sweep 2 Red: (lx + ly) even in [3..20]^2 (162 cells).
    if (lidx < 162u) {
        uint ly = 3u + (lidx / 9u);
        uint lx = 3u + (lidx % 9u) * 2u + ((ly + 1u) & 1u);
        float gs = (sp[ly][lx - 1u] + sp[ly][lx + 1u] + sp[ly - 1u][lx] + sp[ly + 1u][lx] - sd[ly][lx]) * (0.25f * 0.999f);
        sp[ly][lx] += 1.45f * (gs - sp[ly][lx]);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    // Sweep 2 Black on output [4..19]^2 & write all 256 cells.
    uint lx = lid.x + 4u, ly = lid.y + 4u;
    float outP = sp[ly][lx];
    if (((lx + ly) & 1u) != 0u) {
        float gs = (sp[ly][lx - 1u] + sp[ly][lx + 1u] + sp[ly - 1u][lx] + sp[ly + 1u][lx] - sd[ly][lx]) * (0.25f * 0.999f);
        outP += 1.45f * (gs - outP);
    }
    prsOut.write(float4(outP, 0.0f, 0.0f, 1.0f), base + lid);
}

// Fuses velocity projection and dye/silk advection so projected velocity stays in registers.
kernel void ink_project_dye_cs(texture2d<float, access::read> velIn [[texture(0)]],
                               texture2d<float, access::read> prs [[texture(1)]],
                               texture2d<float, access::sample> dyeIn [[texture(2)]],
                               texture2d<float, access::sample> grainTex [[texture(3)]],
                               texture2d<float, access::write> velOut [[texture(4)]],
                               texture2d<float, access::write> dyeOut [[texture(5)]],
                               sampler s [[sampler(0)]],
                               sampler repSmp [[sampler(1)]],
                               constant InkU &u [[buffer(0)]],
                               uint2 tid [[thread_position_in_grid]]) {
    uint2 gid = tid + POOL_ORIGIN;
    float l = prs.read(gid - uint2(1, 0)).r, r = prs.read(gid + uint2(1, 0)).r;
    float up = prs.read(gid - uint2(0, 1)).r, dn = prs.read(gid + uint2(0, 1)).r;
    float2 v = velIn.read(gid).xy - 0.5f * float2(r - l, dn - up);
    velOut.write(float4(v, 0.0f, 1.0f), gid);

    if (u.prevPool.w > 0.5f) {
        float dt = u.brushB.w;
        float2 uv = (float2(gid) + 0.5f) * u.px.zw;
        float rad = length(uv * 2.0f - 1.0f);
        float4 was = dyeIn.sample(s, uv - v * dt, level(0.0f));
        float streak = was.r;
        float2 from = (was.gb - v * dt) / (1.0f + length(v) * dt * 0.85f);
        float fl = length(from);
        if (fl > 1.25f) from *= 1.25f / fl;
        streak *= 1.0f - mix(0.35f, 0.12f, u.metal.x) * dt;
        float speed = length(u.brush.zw);
        float2 center = u.prevPool.z > 0.5f ? closestOnSegment(uv, u.prevPool.xy, u.brush.xy) : u.brush.xy;
        float fall = brushFalloff(uv, center, stirReach(u) * 0.55f) * u.brushB.x;
        // Slightly broader noise frequency in gold avoids 2-texel Nyquist crawl when differentiated.
        float freq = mix(1.40f, 0.72f, u.metal.x);
        float grainy = 0.55f + 0.9f * grainTex.sample(repSmp, uv * freq + u.film.w * 0.045f, level(0.0f)).r;
        float source = u.poolInk.w > 0.5f ? u.wash.w * (0.35f + min(speed, 2.0f)) * 1.6f : min(speed, 2.0f);
        streak = saturate(streak + fall * source * dt * 2.2f * grainy);
        streak *= 1.0f - smoothstep(RP - 0.03f, RP + 0.01f, rad);
        dyeOut.write(float4(streak, from, 1.0f), gid);
    }
}

// Standalone dye step when fluid flow has settled (`!runFlow`) while residual dye is still fading.
kernel void ink_dye_only_cs(texture2d<float, access::sample> dyeIn [[texture(0)]],
                            texture2d<float, access::read> vel [[texture(1)]],
                            texture2d<float, access::sample> grainTex [[texture(2)]],
                            texture2d<float, access::write> dyeOut [[texture(3)]],
                            sampler s [[sampler(0)]],
                            sampler repSmp [[sampler(1)]],
                            constant InkU &u [[buffer(0)]],
                            uint2 tid [[thread_position_in_grid]]) {
    uint2 gid = tid + POOL_ORIGIN;
    float dt = u.brushB.w;
    float2 uv = (float2(gid) + 0.5f) * u.px.zw;
    float rad = length(uv * 2.0f - 1.0f);
    float2 v = vel.read(gid).xy;
    float4 was = dyeIn.sample(s, uv - v * dt, level(0.0f));
    float streak = was.r;
    float2 from = (was.gb - v * dt) / (1.0f + length(v) * dt * 0.85f);
    float fl = length(from);
    if (fl > 1.25f) from *= 1.25f / fl;
    streak *= 1.0f - mix(0.35f, 0.12f, u.metal.x) * dt;
    float speed = length(u.brush.zw);
    float2 center = u.prevPool.z > 0.5f ? closestOnSegment(uv, u.prevPool.xy, u.brush.xy) : u.brush.xy;
    float fall = brushFalloff(uv, center, stirReach(u) * 0.55f) * u.brushB.x;
    float freq = mix(1.40f, 0.72f, u.metal.x);
    float grainy = 0.55f + 0.9f * grainTex.sample(repSmp, uv * freq + u.film.w * 0.045f, level(0.0f)).r;
    float source = u.poolInk.w > 0.5f ? u.wash.w * (0.35f + min(speed, 2.0f)) * 1.6f : min(speed, 2.0f);
    streak = saturate(streak + fall * source * dt * 2.2f * grainy);
    streak *= 1.0f - smoothstep(RP - 0.03f, RP + 0.01f, rad);
    dyeOut.write(float4(streak, from, 1.0f), gid);
}

kernel void ink_wave_cs(texture2d<float, access::sample> waveIn [[texture(0)]],
                        texture2d<float, access::write> waveOut [[texture(1)]],
                        sampler s [[sampler(0)]],
                        constant InkU &u [[buffer(0)]],
                        uint2 tid [[thread_position_in_grid]]) {
    uint2 gid = tid + POOL_ORIGIN;
    float2 t = u.px.zw;
    float2 uv = (float2(gid) + 0.5f) * t;
    float2 c = uv * 2.0f - 1.0f;
    float r = length(c);
    float2 e = r > 1e-4f ? c / r : float2(0.0f);
    float rc = min(r, RP - 2.0f * t.x);
    float2 p = e * rc * 0.5f + 0.5f;
    float2 hc = waveIn.sample(s, p, level(0.0f)).rg;
    float lap = waveIn.sample(s, p - float2(t.x, 0), level(0.0f)).r
              + waveIn.sample(s, p + float2(t.x, 0), level(0.0f)).r
              + waveIn.sample(s, p - float2(0, t.y), level(0.0f)).r
              + waveIn.sample(s, p + float2(0, t.y), level(0.0f)).r - 4.0f * hc.r;
    float h = hc.r + (hc.r - hc.g) * mix(0.975f, 0.915f, u.metal.x) + 0.23f * lap;
    float2 center = u.prevPool.z > 0.5f ? closestOnSegment(p, u.prevPool.xy, u.brush.xy) : u.brush.xy;
    h += brushFalloff(p, center, u.brushB.z * 0.52f) * u.brushInk.w * (1.0f - 0.35f * u.metal.x);
    h *= mix(0.996f, 0.972f, u.metal.x);
    h += dot(p * 2.0f - 1.0f, u.sway.xy);
    waveOut.write(float4(h, hc.r, 0.0f, 1.0f), gid);
}

// Precomputes isotropic 3x3 Sobel surface slope + wave height + streak so `ink_render` gets a
// smooth C1 normal via a single bilinear sample instead of 14 boxy per-pixel finite differences.
kernel void ink_surf_cs(texture2d<float, access::read> wave [[texture(0)]],
                        texture2d<float, access::read> prs [[texture(1)]],
                        texture2d<float, access::read> dye [[texture(2)]],
                        texture2d<float, access::write> surfOut [[texture(3)]],
                        constant InkU &u [[buffer(0)]],
                        uint2 tid [[thread_position_in_grid]]) {
    uint2 g = tid + POOL_ORIGIN;

    float h00 = wave.read(g + uint2(-1, -1)).r, h10 = wave.read(g + uint2(0, -1)).r, h20 = wave.read(g + uint2(1, -1)).r;
    float h01 = wave.read(g + uint2(-1,  0)).r, h11 = wave.read(g).r,                h21 = wave.read(g + uint2(1,  0)).r;
    float h02 = wave.read(g + uint2(-1,  1)).r, h12 = wave.read(g + uint2(0,  1)).r, h22 = wave.read(g + uint2(1,  1)).r;
    float2 gh = float2((h20 + 2.0f * h21 + h22) - (h00 + 2.0f * h01 + h02),
                       (h02 + 2.0f * h12 + h22) - (h00 + 2.0f * h10 + h20)) * 0.25f;

    float p00 = prs.read(g + uint2(-1, -1)).r, p10 = prs.read(g + uint2(0, -1)).r, p20 = prs.read(g + uint2(1, -1)).r;
    float p01 = prs.read(g + uint2(-1,  0)).r,                                     p21 = prs.read(g + uint2(1,  0)).r;
    float p02 = prs.read(g + uint2(-1,  1)).r, p12 = prs.read(g + uint2(0,  1)).r, p22 = prs.read(g + uint2(1,  1)).r;
    float2 gp = float2((p20 + 2.0f * p21 + p22) - (p00 + 2.0f * p01 + p02),
                       (p02 + 2.0f * p12 + p22) - (p00 + 2.0f * p10 + p20)) * 0.25f;

    float d00 = dye.read(g + uint2(-1, -1)).r, d10 = dye.read(g + uint2(0, -1)).r, d20 = dye.read(g + uint2(1, -1)).r;
    float d01 = dye.read(g + uint2(-1,  0)).r, d11 = dye.read(g).r,                d21 = dye.read(g + uint2(1,  0)).r;
    float d02 = dye.read(g + uint2(-1,  1)).r, d12 = dye.read(g + uint2(0,  1)).r, d22 = dye.read(g + uint2(1,  1)).r;
    float2 gs = float2((d20 + 2.0f * d21 + d22) - (d00 + 2.0f * d01 + d02),
                       (d02 + 2.0f * d12 + d22) - (d00 + 2.0f * d10 + d20)) * 0.25f;

    float2 slope = gh * 2.2f + gp * 9.0f + gs * mix(0.25f, 1.7166667f, u.metal.x);
    surfOut.write(float4(slope, h11, d11), g);
}

// MARK: Wall Film (逼墨)

static float ringNoise(float2 e, float r, float kAng, float kRad) {
    float z = r * kRad, zi = floor(z), zf = z - zi;
    float u = zf * zf * (3.0f - 2.0f * zf);
    float2 p = e * kAng;
    return mix(inoise(p + float2(zi * 17.3f, zi * 31.7f)),
               inoise(p + float2((zi + 1.0f) * 17.3f, (zi + 1.0f) * 31.7f)), u);
}

static float filmPin(float2 uv) {
    float2 c = uv * 2.0f - 1.0f;
    float r = length(c);
    float2 e = r > 1e-4f ? c / r : float2(1.0f, 0.0f);
    float streaks = ringNoise(e, r, 70.0f, 5.0f) * (0.5f + ringNoise(e, r + 3.5f, 19.0f, 2.0f));
    return 0.012f + 0.05f * streaks + 0.012f * inoise(uv * 60.0f);
}

kernel void ink_film_cs(texture2d<float, access::sample> filmIn [[texture(0)]],
                        texture2d<float, access::write> filmOut [[texture(1)]],
                        sampler s [[sampler(0)]],
                        constant InkU &u [[buffer(0)]],
                        uint2 gid [[thread_position_in_grid]]) {
    float tx = u.prev.w;
    float2 uv = (float2(gid) + 0.5f) * tx;
    float2 c = uv * 2.0f - 1.0f;
    float r = length(c);
    // Skip the pool interior and outside the outer lip (over half the 640x640 grid).
    if (r <= RP - 0.036f || r >= RO - 0.004f) {
        filmOut.write(float4(0.0f, 0.0f, 0.0f, 1.0f), gid);
        return;
    }

    float dt = u.brushB.w;
    float2 e = c / max(r, 1e-4f);
    float2 tng = float2(-e.y, e.x);

    float wander = (ringNoise(e, r, 11.0f, 18.0f) - 0.5f) * 1.1f;
    float2 down = normalize(-e + tng * wander);
    float slope = 0.06f + 0.94f * (1.0f - smoothstep(RI - 0.05f, RI + 0.03f, r));
    float lane = 0.35f + 1.5f * pow(ringNoise(e, r + 1.6f, 34.0f, 2.5f), 1.6f);

    float pin = filmPin(uv);
    float h = filmIn.sample(s, uv, level(0.0f)).r;
    float held = min(h, pin);

    float2 up = uv - down * tx * 1.5f;
    float mHere = max(0.0f, h - pin);
    float mUp = max(0.0f, filmIn.sample(s, up, level(0.0f)).r - filmPin(up));
    float m = max(mHere, mUp);
    float speed = slope * lane * (0.006f + 0.22f * m + 0.55f * m * m) * (1.0f - 0.65f * u.metal.x);
    float2 src = uv - down * min(speed, 0.6f) * dt;
    float arriving = max(0.0f, filmIn.sample(s, src, level(0.0f)).r - filmPin(src));
    float side = max(filmIn.sample(s, uv + tng * tx * 1.5f, level(0.0f)).r,
                     filmIn.sample(s, uv - tng * tx * 1.5f, level(0.0f)).r);
    arriving *= 1.0f - 0.9f * dt * saturate((side - h) * 3.0f);
    arriving *= 1.0f - 0.12f * dt;

    held *= 1.0f - 0.035f * dt;
    float f = held + arriving;

    if (u.prev.z > 0.5f && u.film.x > 0.001f) {
        float d = segmentDistance(uv, u.prev.xy, u.brush.xy);
        float rad = u.tuft.w * (0.75f + 0.9f * u.brushB.y);
        if (d < rad * 1.25f) {
            float2 mv = u.brush.xy - u.prev.xy;
            float2 across = length(mv) > 1e-5f ? float2(-mv.y, mv.x) / length(mv) : tng;
            float lat = dot(uv, across);
            float bristle = 0.6f + 0.55f * inoise(float2(lat * 240.0f, 3.0f)) * (0.6f + 0.8f * inoise(float2(lat * 60.0f, 11.0f)));
            float edge = 1.0f - smoothstep(rad * 0.7f, rad, d + (inoise(uv * 120.0f) - 0.5f) * rad * 0.14f);
            float ridge = 1.0f + 0.9f * smoothstep(rad * 0.45f, rad * 0.85f, d);
            f = max(f, u.film.x * edge * bristle * ridge);
        }
    }
    f = min(f, 1.8f);
    f *= smoothstep(RP - 0.035f, RP - 0.005f, r) * (1.0f - smoothstep(RO - 0.03f, RO - 0.005f, r));
    filmOut.write(float4(f, 0.0f, 0.0f, 1.0f), gid);
}

// MARK: Picture

static float capsuleSD(float2 p, float2 a, float2 b, float ra, float rb) {
    float2 ba = b - a;
    float h = length(ba);
    if (h <= abs(rb - ra) + 1e-4f) {
        return rb >= ra ? length(p - b) - rb : length(p - a) - ra;
    }
    float2 ax = ba / h;
    float2 q = float2(abs(dot(p - a, float2(-ax.y, ax.x))), dot(p - a, ax));
    float bb = (ra - rb) / h;
    float aa = sqrt(max(0.0f, 1.0f - bb * bb));
    float k = dot(q, float2(-bb, aa));
    if (k < 0.0f) return length(q) - ra;
    if (k > aa * h) return length(q - float2(0.0f, h)) - rb;
    return dot(q, float2(aa, bb)) - ra;
}

static half3 goldPoolH(half tone) {
    half3 c = mix(half3(0.60h, 0.30h, 0.0h), half3(0.76h, 0.47h, 0.0h), smoothstep(0.0h, 0.35h, tone));
    c = mix(c, half3(0.87h, 0.65h, 0.01h), smoothstep(0.28h, 0.62h, tone));
    c = mix(c, half3(0.97h, 0.83h, 0.04h), smoothstep(0.58h, 0.92h, tone));
    return mix(c, half3(1.0h, 0.95h, 0.50h), smoothstep(0.92h, 1.3h, tone));
}

fragment half4 ink_render(FSOut in [[stage_in]],
                          texture2d<half> surf0 [[texture(0)]],
                          texture2d<half> surf1 [[texture(1)]],
                          texture2d<float> dye0 [[texture(2)]],
                          texture2d<float> dye1 [[texture(3)]],
                          texture2d<half> filmTex [[texture(4)]],
                          texture2d<half> silkTex [[texture(5)]],
                          texture2d<half> grainTex [[texture(6)]],
                          texture2d<half, access::read> baseTex [[texture(7)]],
                          sampler s [[sampler(0)]],
                          sampler mipSmp [[sampler(1)]],
                          sampler repSmp [[sampler(2)]],
                          constant InkU &u [[buffer(0)]]) {
    float2 uv = in.uv;
    float2 c = uv * 2.0f - 1.0f;
    float r = length(c);
    float aa = 2.5f / u.px.x;
    float sr = length(c - float2(0.008f, 0.018f));
    if (sr > RO + 0.03f && r > RO + aa) return half4(0.0h);

    uint2 gid = uint2(in.pos.xy);
    bool stained = u.metal.w > 0.5f;
    // Outer 68% of the view is pure static porcelain + shadow unless 逼墨 stained the wall.
    if (r > 0.648f && !stained) {
        return baseTex.read(gid);
    }

    float2 e = r > 1e-4f ? c / r : float2(0.0f);
    half2 eh = half2(e);
    half surfAlpha = half(u.metal.y);

    // Waterline heave only matters near the edge of the pool (r > 0.44).
    float rp = RP;
    if (r > 0.44f && r < 0.655f) {
        float2 t = u.px.zw;
        float2 edge = e * (RP - 3.0f * t.x) * 0.5f + 0.5f;
        float2 along = float2(-e.y, e.x) * t.x * 1.5f;
        half he0 = mix(surf0.sample(s, edge + along).z, surf1.sample(s, edge + along).z, surfAlpha);
        half he1 = mix(surf0.sample(s, edge - along).z, surf1.sample(s, edge - along).z, surfAlpha);
        float he = float(he0 + he1) * (0.5f * HEAVE) + dot(e, u.sway.zw);
        rp = RP + 0.032f * he / (1.0f + abs(he));
    }

    half depth = half(1.0f - smoothstep(rp - 0.11f, rp + 0.012f, r));
    half liquid = half(1.0f - smoothstep(rp - 0.004f, rp + 0.012f, r));
    if (liquid <= 0.0h && depth <= 0.0h && !stained && r > rp + 0.025f) {
        return baseTex.read(gid);
    }

    // Wall film is zero inside the deep pool and zero everywhere until the brush scrapes the wall.
    half film = 0.0h, wetFilm = 0.0h;
    half2 gf = half2(0.0h);
    if (stained && liquid < 0.999h && r > RP - 0.04f && r < RO) {
        float ft = u.prev.w;
        film = filmTex.sample(s, uv).r;
        if (film > 1e-4h) {
            gf = half2(filmTex.sample(s, uv + float2(ft, 0)).r - filmTex.sample(s, uv - float2(ft, 0)).r,
                       filmTex.sample(s, uv + float2(0, ft)).r - filmTex.sample(s, uv - float2(0, ft)).r);
            wetFilm = smoothstep(0.1h, 0.3h, film);
        } else if (depth <= 0.0h && r > rp + 0.025f) {
            return baseTex.read(gid);
        }
    }

    half3 Lh = normalize(half3(-0.45h, -0.6h, 0.66h));
    half3 H = normalize(Lh + half3(0.0h, 0.0h, 1.0h));
    half wall = half(smoothstep(RP - 0.03f, RP + 0.04f, r) * (1.0f - smoothstep(RI - 0.05f, RI + 0.02f, r)));
    half lip = half(smoothstep(RO - 0.075f, RO, r));
    half3 n = normalize(half3(-eh * wall * 0.95h + eh * lip * 1.2h, 1.0h));
    half gloss = 0.0h;
    if (wetFilm > 0.0h) {
        half3 nf = normalize(half3(n.xy - gf * 1.6h * wetFilm, n.z));
        half ndh = saturate(dot(nf, H));
        gloss = pow(ndh, 110.0h) * 0.4h + pow(ndh, 10.0h) * 0.035h;
    }

    half4 sf = r < 0.655f ? mix(surf0.sample(s, uv), surf1.sample(s, uv), surfAlpha) : half4(0.0h);
    half2 slope = sf.xy + half2(u.sway.zw * 0.03f);
    half streak = sf.w;
    half3 ns = normalize(half3(-slope, 1.0h));
    half glint = liquid > 0.0h ? pow(saturate(dot(ns, H)), 90.0h) * 0.5h : 0.0h;

    // Gold ink fast path: skips baseTex read inside the opaque pool (cover > 0.9995) and all dark-ink work.
    if (u.metal.x > 0.5f) {
        half cover = 1.0h - exp(-(depth * 9.0h + film * 7.0h * (1.0h - liquid)));
        if (cover <= 1e-4h) return baseTex.read(gid);

        half shade = 0.0h, ring = 0.0h;
        if (u.film.z > 0.5f && liquid > 0.0h) {
            float hgt = u.film.y;
            float2 dir = u.tuft.xy;
            float2 tip = u.brush.xy;
            float2 root = tip + dir * u.tuft.z;
            float rr = u.tuft.w;
            float away = saturate(dot(uv - tip, dir) / 0.55f);
            float fade = (1.0f - away) * (1.0f - away) / (1.0f + 5.0f * hgt);
            if (fade > 1e-3f) {
                shade = half((1.0f - smoothstep(-0.03f, 0.06f, capsuleSD(uv - float2(0.012f, 0.016f), tip, root, 0.003f, rr)))
                             * fade * smoothstep(0.02f, 0.16f, dot(uv - tip, dir)));
            }
            float touching = (1.0f - smoothstep(0.0f, 0.05f, hgt)) * u.brushB.x;
            if (touching > 0.0f) {
                float dr = length(uv - tip) - (0.012f + rr * 0.45f * u.brushB.y);
                ring = half(exp(-dr * dr / 0.00003f) * 0.16f * touching);
            }
        }

        half3 metal = half3(0.0h);
        if (liquid > 0.0h) {
            half2 swell = slope * 1.5h;
            swell *= 0.42h / (0.42h + length(swell));
            half climb = half(smoothstep(rp - 0.09f, rp, r));
            half2 lean = -swell - eh * climb * climb * 0.5h;
            half2 lq = (half2(c) + lean * 0.8h - half2(-0.12h, -0.16h)) * (1.0h / 0.42h);
            half lamp = exp(-dot(lq, lq));

            float2 silkOff = mix(dye0.sample(s, uv).gb, dye1.sample(s, uv).gb, u.metal.z);
            float2 silkUV = (c + silkOff * 2.0f) * (1.0f / 6.4f) + 0.5f;
            half2 silk = silkTex.sample(mipSmp, silkUV).rg;
            half grain = grainTex.sample(repSmp, uv * 4.0625f).r - 0.5h;

            half still = 0.37h + 0.32h * lamp + 0.75h * dot(lean, GOLD_LIGHT_H)
                       + max(silk.x, -0.42h) * (0.50h + 0.25h * lamp)
                       + silk.y * (0.12h + 0.12h * lamp) + 0.12h * streak;
            half2 wallN = n.xy * 0.5h - gf * 2.4h;
            half tone = mix(0.50h + 0.8h * dot(wallN, GOLD_LIGHT_H), still, liquid);
            tone += grain * (0.04h + 0.07h * lamp * liquid);
            metal = goldPoolH(tone);

            float across = (r - (rp - 0.075f) - float(swell.x) * 0.12f) * (1.0f / 0.034f);
            float lit = dot(e, normalize(float2(0.86f, 0.5f)) + float2(swell) * 0.6f);
            half window = half((1.0f - smoothstep(0.1f, 1.0f, abs(across) + 0.8f * smoothstep(0.99f, 0.90f, lit)))
                               * smoothstep(0.90f, 0.95f, lit));
            half back = half(exp(-pow((r - (rp - 0.035f)) * (1.0f / 0.012f), 2.0f))
                             * smoothstep(0.55f, 0.95f, dot(e, normalize(float2(-0.92f, 0.4f)))));
            metal = mix(metal, half3(1.0h, 0.985h, 0.86h), liquid * (1.0h - shade) * max(window * 0.9h, back * 0.6h));
            metal *= half3(1.0h) - half3(0.14h, 0.22h, 0.30h) * shade * liquid;
            metal += liquid * (glint * 0.3h + ring) + gloss * wetFilm * (1.0h - liquid);
            half wallShade = liquid * half(smoothstep(rp - 0.12f, rp, r)) * saturate(dot(eh, half2(-0.4504h, -0.6006h)) * 1.3h);
            metal *= half3(1.0h) - half3(0.2h, 0.34h, 0.4h) * wallShade;
        } else {
            half2 wallN = n.xy * 0.5h - gf * 2.4h;
            metal = goldPoolH(0.50h + 0.8h * dot(wallN, GOLD_LIGHT_H)) + gloss * wetFilm;
        }

        if (cover > 0.9995h && r < RO - aa) {
            return half4(metal, 1.0h);
        }
        half ndl = saturate(dot(n, Lh));
        half3 porcelain = half3(0.985h, 0.98h, 0.965h) * (0.56h + 0.62h * ndl)
                        + pow(saturate(dot(n, H)), 48.0h) * 0.3h * (wall + lip);
        porcelain *= 1.0h - 0.06h * half(smoothstep(RI - 0.01f, RI + 0.004f, r) * (1.0f - smoothstep(RI + 0.004f, RI + 0.03f, r)));
        porcelain *= mix(half3(1.0h), half3(1.0h, 0.90h, 0.70h), 0.8h * (1.0h - half(smoothstep(RP, RI + 0.02f, r))));
        if (r < RO - aa) {
            return half4(mix(porcelain, metal, cover), 1.0h);
        }
        float body = 1.0f - smoothstep(RO - aa, RO + aa, r);
        float4 outc = float4(0.0f, 0.0f, 0.0f, 0.42f * (1.0f - smoothstep(RO - 0.08f, RO + 0.03f, sr)));
        return half4(over(outc, float3(mix(porcelain, metal, cover)), body));
    }

    // Regular ink & water path.
    half rimDark = saturate(length(gf) * 5.0h) * (1.0h - wetFilm);
    float thick = float(depth) * 8.0f + float(film * 3.2h + rimDark * 0.3h + wetFilm * film * 4.0h) * float(1.0h - liquid);
    bool water = u.poolInk.w > 0.5f;
    float body = 1.0f - smoothstep(RO - aa, RO + aa, r);
    half ndl = saturate(dot(n, Lh));
    float3 porcelain = float3(0.985f, 0.98f, 0.965f) * (0.56f + 0.62f * float(ndl))
                     + pow(saturate(float(dot(n, H))), 48.0f) * 0.3f * float(wall + lip);
    porcelain *= 1.0f - 0.06f * smoothstep(RI - 0.01f, RI + 0.004f, r) * (1.0f - smoothstep(RI + 0.004f, RI + 0.03f, r));
    if (water) {
        float line = exp(-pow((r - 0.875f) / 0.007f, 2.0f));
        porcelain = mix(porcelain, float3(0.16f, 0.3f, 0.58f) * (0.6f + 0.5f * float(ndl)), line * 0.85f);
        thick = float(depth) * (0.9f + 0.5f * smoothstep(rp, 0.0f, r));
        porcelain *= mix(float3(1.0f), float3(0.90f, 0.955f, 0.965f), float(depth));
    }
    half3 col = half3(porcelain * exp(-u.poolInk.rgb * thick));
    if (water) col *= half3(exp(-u.wash.rgb * float(streak) * 1.6f * float(depth)));
    col += gloss * wetFilm * (1.0h - liquid);

    if (liquid > 0.0h) {
        half2 q = ns.xy * 2.4h + half2(c) * 0.55h;
        half2 ql = q - half2(-0.15h, -0.17h);
        ql = half2(ql.x * 0.82h + ql.y * 0.57h, -ql.x * 0.57h + ql.y * 0.82h) / half2(0.20h, 0.085h);
        half dl = dot(ql, ql);
        half light = (1.0h - smoothstep(0.2h, 1.9h, dl)) * 0.16h + exp(-dl * 1.6h) * 0.07h + exp(-dl * 0.25h) * 0.05h;
        half2 qb = (q - half2(0.2h, 0.22h)) / half2(0.16h, 0.07h);
        half bounce = exp(-dot(qb, qb) * 1.2h) * 0.035h;
        half sky = 0.028h + 0.045h * saturate(0.5h - 0.5h * (half(c.y) + ns.y * 3.0h));

        half mirror = 0.0h, ring = 0.0h;
        half3 mirrorTint = half3(0.0h);
        if (u.film.z > 0.5f) {
            float hgt = u.film.y;
            float2 p = uv + float2(ns.xy) * (0.05f + 0.1f * hgt);
            float2 dir = u.tuft.xy;
            float2 tip = u.brush.xy;
            float2 root = tip + dir * u.tuft.z;
            float rr = u.tuft.w;
            float soft = 0.006f + 0.05f * hgt;
            float away = saturate(dot(p - tip, dir) / 0.55f);
            float fade = (1.0f - away) * (1.0f - away) / (1.0f + 5.0f * hgt);
            if (fade > 1e-3f) {
                float sdt = capsuleSD(p, tip, root, 0.003f, rr);
                float sdh = capsuleSD(p, root, root + dir * 1.2f, rr * 0.82f, rr * 0.82f);
                float tuftA = (1.0f - smoothstep(-soft, soft, sdt)) * fade;
                float handleA = (1.0f - smoothstep(-soft, soft, sdh)) * fade * (1.0f - tuftA);
                mirror = half(tuftA * 0.75f + handleA * 0.35f);
                float lat = dot(p - tip, float2(-dir.y, dir.x)) / max(rr, 1e-3f);
                mirrorTint = half3(u.brushInk.rgb * (handleA * 0.13f * max(0.0f, 1.0f - 0.5f * lat * lat)));
            }
            float touching = (1.0f - smoothstep(0.0f, 0.05f, hgt)) * u.brushB.x;
            if (touching > 0.0f) {
                float dr = length(uv - tip) - (0.012f + rr * 0.45f * u.brushB.y);
                ring = half(exp(-dr * dr / 0.00003f) * 0.16f * touching);
            }
        }

        half3 swirl = water ? half3(0.0h) : half3(mix(float3(0.42f, 0.42f, 0.44f), exp(-u.poolInk.rgb * 0.35f), 0.5f)) * streak * 0.22h;
        half3 reflected = half3(1.0h, 0.975h, 0.93h) * (light + bounce) * (1.0h - mirror)
                        + sky * (1.0h - 0.6h * mirror) + mirrorTint + glint + ring;
        col += liquid * (reflected + swirl * (0.4h + 0.6h * depth));
    }

    half men = half(exp(-pow((r - rp) * (1.0f / 0.007f), 2.0f)));
    col += men * (0.05h + 0.13h * saturate(-dot(eh, half2(-0.4504h, -0.6006h)) * 1.4h));

    if (r < RO - aa) {
        return half4(col, 1.0h);
    }
    float4 outc = float4(0.0f, 0.0f, 0.0f, 0.42f * (1.0f - smoothstep(RO - 0.08f, RO + 0.03f, sr)));
    return half4(over(outc, float3(col), body));
}
