#include <metal_stdlib>
using namespace metal;

// 特效：雪. The snow is a layer of its own over the finished picture; nothing here writes to
// the sheet's ink.

struct SnowFS {
    float4 pos [[position]];
};

vertex SnowFS snow_fs_vert(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    SnowFS o;
    o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
    return o;
}

static float snowHash(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

static float snowNoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(snowHash(i), snowHash(i + float2(1.0, 0.0)), f.x),
               mix(snowHash(i + float2(0.0, 1.0)), snowHash(i + float2(1.0, 1.0)), f.x), f.y);
}

// How much ink covers each cell of the snow's grid, read from the sheet's own layers the way
// the composite adds them up. The target is the grid; the sheet is many times finer.
fragment float snow_sense_frag(SnowFS in [[stage_in]],
                               texture2d<float> wetT [[texture(0)]],
                               texture2d<float> dryT [[texture(1)]],
                               texture2d<float> fineT [[texture(2)]],
                               texture2d<float> strokeT [[texture(3)]],
                               sampler smp [[sampler(0)]],
                               constant float4 &grid [[buffer(0)]]) {
    float cover = 0.0;
    for (int j = 0; j < 2; j++) {
        for (int i = 0; i < 2; i++) {
            float2 uv = (in.pos.xy + (float2(i, j) - 0.5) * 0.5) / grid.xy;
            float4 fine = fineT.sample(smp, uv), stroke = strokeT.sample(smp, uv);
            float3 density = dryT.sample(smp, uv).rgb + fine.rgb + stroke.rgb
                           + wetT.sample(smp, uv).rgb * 1.12;
            float peak = max(density.r, max(density.g, density.b));
            peak = 3.1 * (1.0 - exp(-peak * 1.6 / 3.1));
            // Gold is in the alpha of both, see Paper.metal.
            cover += 1.0 - exp(-peak - max(0.0, -fine.a) - stroke.a);
        }
    }
    return cover * 0.25;
}

struct SnowU {
    float4 rect;   // the sheet in target pixels: origin, size
    float4 view;   // target size, opacity, time
    float4 grid;   // grid size, sheet size in sheet pixels
};

// The snow lying on the strokes. `mask` holds, a cell at a time, how much of the cell is under
// snow; smoothed and cut at the half it gives a round, lumpy outline, and its slope stands in
// for the snow's surface when it is lit.
fragment float4 snow_cap_frag(SnowFS in [[stage_in]],
                              texture2d<float> mask [[texture(0)]],
                              sampler smp [[sampler(0)]],
                              constant SnowU &u [[buffer(0)]]) {
    float2 uv = (in.pos.xy - u.rect.xy) / u.rect.zw;
    if (any(uv < 0.0) || any(uv > 1.0)) return float4(0.0);
    float2 cell = 1.0 / u.grid.xy;
    float2 d = 1.0 * cell;
    float m00 = mask.sample(smp, uv + float2(-d.x, -d.y)).r;
    float m10 = mask.sample(smp, uv + float2(d.x, -d.y)).r;
    float m01 = mask.sample(smp, uv + float2(-d.x, d.y)).r;
    float m11 = mask.sample(smp, uv + float2(d.x, d.y)).r;
    // The shadow falls down and to the right, a little way off.
    float2 off = float2(0.9, 1.5) * cell;
    float ms = 0.5 * (mask.sample(smp, uv - off).r + mask.sample(smp, uv - off * 0.55).r);
    float m = 0.25 * (m00 + m10 + m01 + m11);
    if (m <= 0.001 && ms <= 0.001) return float4(0.0);

    float2 g = uv * u.grid.xy;
    // A ragged edge: packed snow does not end in a clean line.
    float edge = m + 0.11 * (snowNoise(g * 0.8) - 0.5) + 0.05 * (snowNoise(g * 2.6) - 0.5);
    float w = max(fwidth(edge) * 0.8, 0.02);
    float a = smoothstep(0.5 - w, 0.5 + w, edge);

    float2 slope = float2(m10 + m11 - m00 - m01, m01 + m11 - m00 - m10);
    float3 n = normalize(float3(-slope, 0.55));
    float lit = saturate(dot(n, normalize(float3(-0.45, -0.65, 0.62))));
    // Blue-grey where it turns away from the light, white where it faces it.
    float3 col = mix(float3(0.76, 0.82, 0.92), float3(1.0), smoothstep(0.18, 0.66, lit));
    // Deep in the drift it is a touch brighter than at its thin rim.
    col *= 0.94 + 0.06 * smoothstep(0.5, 1.0, m);
    col *= 0.975 + 0.025 * snowHash(floor(in.pos.xy));

    float shadow = 0.34 * smoothstep(0.25, 0.85, ms) * (1.0 - a);
    return float4(col * a, a + shadow) * u.view.z;
}

// A flake in the air, or a lump of snow knocked off a stroke. Layout must match
// `SnowLayer.Speck`.
struct Speck {
    float4 a;   // sheet x, y, radius (sheet pixels), opacity
    float4 b;   // softness, seed, defocus, 0
};

struct SpeckV {
    float4 pos [[position]];
    float2 q;
    float alpha [[flat]];
    float soft [[flat]];
    float seed [[flat]];
    float defocus [[flat]];
};

vertex SpeckV snow_speck_vert(uint vid [[vertex_id]], uint iid [[instance_id]],
                              const device Speck *specks [[buffer(0)]],
                              constant SnowU &u [[buffer(1)]]) {
    Speck s = specks[iid];
    float2 corner = float2(vid & 1, vid >> 1) * 2.0 - 1.0;
    float k = u.rect.z / u.grid.z;
    // Never thinner than the screen can show.
    float r = max(s.a.z * k, 0.9) + 1.0;
    float2 p = u.rect.xy + s.a.xy * k + corner * r;
    SpeckV o;
    o.pos = float4(p.x / u.view.x * 2.0 - 1.0, 1.0 - p.y / u.view.y * 2.0, 0.0, 1.0);
    o.q = corner * r / (r - 1.0);
    o.alpha = s.a.w * u.view.z;
    o.soft = s.b.x;
    o.seed = s.b.y;
    o.defocus = s.b.z;
    return o;
}

fragment float4 snow_speck_frag(SpeckV in [[stage_in]]) {
    float2 q = in.q;
    float len = length(q);
    if (len >= 1.0) discard_fragment();
    // Not quite round, while it is sharp enough to tell.
    if (in.soft < 0.9) len *= 1.0 + 0.12 * sin(atan2(q.y, q.x) * 3.0 + in.seed * 6.283) * (1.0 - in.soft);
    float a = (1.0 - smoothstep(1.0 - in.soft, 1.0, len)) * in.alpha;
    // Shaded underneath, so that it shows against white paper too.
    float3 col = mix(float3(1.0), float3(0.76, 0.83, 0.94), saturate(q.y * 0.55 + q.x * 0.25 + 0.2));
    if (in.defocus > 0.0) {
        // Out of focus, close to the lens: no edge and no shading left, only a soft haze of
        // light that thins out from the middle.
        float haze = (exp(-4.0 * len * len) - 0.0183) / 0.9817;
        a = mix(a, haze * in.alpha, in.defocus);
        col = mix(col, float3(0.97, 0.98, 1.0), in.defocus);
    }
    return float4(col * a, a);
}
