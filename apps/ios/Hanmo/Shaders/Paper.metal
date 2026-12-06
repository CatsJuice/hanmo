#include <metal_stdlib>
using namespace metal;

// Ink-on-paper simulation.
//
//   wet  (RGBA16F)  rgb = mobile pigment (absorbance), a = water
//   dry  (RGBA16F)  rgb = pigment fixed in the fibres (absorbance)
//   paper (RGBA8)   r = permeability / 1.5, g = surface grain, b = visible fibre, a = gold flecks
//
// Colour on screen is `paper * exp(-(dry + wet))`, so overlapping washes darken the way real ink does.

struct FSOut {
    float4 pos [[position]];
    float2 uv;
};

vertex FSOut fs_vert(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    FSOut o;
    o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
    o.uv = float2(p.x, 1.0 - p.y);
    return o;
}

static float hash21(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

static float vnoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash21(i), hash21(i + float2(1, 0)), u.x),
               mix(hash21(i + float2(0, 1)), hash21(i + float2(1, 1)), u.x), u.y);
}

static float fbm(float2 p) {
    float a = 0.5, s = 0.0;
    for (int i = 0; i < 5; i++) {
        s += a * vnoise(p);
        p = p * 2.03 + 17.7;
        a *= 0.5;
    }
    return s / 0.96875;
}

// MARK: Paper structure

struct PaperGenU {
    float4 a; // seed, fibre amount, feature scale (px), flecks
};

fragment float4 papergen_frag(FSOut in [[stage_in]], constant PaperGenU &u [[buffer(0)]]) {
    float2 p = in.pos.xy;
    float seed = u.a.x, fibre = u.a.y, s = u.a.z;

    float cloud = fbm(p / (s * 16.0) + seed);
    float fine = fbm(p / (s * 2.4) + seed * 3.1);
    float tooth = vnoise(p / (s * 0.8) + seed * 7.0);

    float fib = 0.0;
    for (int i = 0; i < 4; i++) {
        float ang = seed + float(i) * 0.83;
        float2 d = float2(cos(ang), sin(ang));
        float2 q = float2(dot(p, d) / (s * 26.0), dot(p, float2(-d.y, d.x)) / (s * 1.1));
        fib = max(fib, pow(vnoise(q + float(i) * 37.0), 7.0));
    }

    // Dense patches of pulp hold ink back; long fibres wick it along their length.
    float pulp = 0.45 * cloud + 0.35 * fine + 0.2 * tooth;
    float perm = clamp(0.2 + 2.3 * pulp * pulp + 0.9 * fib * fibre, 0.12, 1.5);
    float grain = saturate(0.5 * fine + 0.35 * tooth + 0.35 * fib * fibre);

    float fleck = 0.0;
    if (u.a.w > 0.0) {
        float cs = s * 11.0;
        float2 cell = floor(p / cs);
        float h = hash21(cell + seed);
        float2 c = (cell + 0.25 + 0.5 * float2(hash21(cell + 3.0), hash21(cell + 9.0))) * cs;
        float2 d = (p - c) / cs;
        float ang = h * 40.0;
        d = float2(d.x * cos(ang) - d.y * sin(ang), d.x * sin(ang) + d.y * cos(ang));
        float rad = 0.05 + 0.16 * hash21(cell + 21.0);
        float shape = max(abs(d.x), abs(d.y) * 1.6) + 0.08 * vnoise(p / (s * 0.9));
        fleck = h > 0.9 ? 1.0 - smoothstep(rad * 0.75, rad, shape) : 0.0;
    }
    return float4(perm / 1.5, grain, fib, fleck);
}

// MARK: Brush footprint

struct Stamp {
    float4 tipRoot; // tip.xy, root.xy (sim px)
    float4 radii;   // tip radius, root radius, dryness, distance along stroke
    float4 pigment; // rgb pigment, a water
    float4 misc;    // edge raggedness, bristle seed, axis.xy
    float4 extra;   // how far a wet edge feathers into the paper (px), unused
};

struct StampV {
    float4 pos [[position]];
    uint iid [[flat]];
};

vertex StampV stamp_vert(uint vid [[vertex_id]], uint iid [[instance_id]],
                         const device Stamp *stamps [[buffer(0)]],
                         constant float4 &simSize [[buffer(1)]]) {
    Stamp s = stamps[iid];
    float2 lo = min(s.tipRoot.xy - s.radii.x, s.tipRoot.zw - s.radii.y) - 3.0 - s.extra.x;
    float2 hi = max(s.tipRoot.xy + s.radii.x, s.tipRoot.zw + s.radii.y) + 3.0 + s.extra.x;
    float2 corner = float2(vid & 1, (vid >> 1) & 1);
    float2 px = mix(lo, hi, corner);
    StampV o;
    o.pos = float4(px.x / simSize.x * 2.0 - 1.0, 1.0 - px.y / simSize.y * 2.0, 0.0, 1.0);
    o.iid = iid;
    return o;
}

// Teardrop: a capsule whose two ends have different radii (after Inigo Quilez).
static float teardrop(float2 p, float2 a, float2 b, float ra, float rb) {
    float2 ba = b - a;
    float h = length(ba);
    if (h <= abs(rb - ra) + 1e-3) {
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

struct StampOut {
    float4 wet [[color(0)]];
    float4 dry [[color(1)]];
};

static float4 paperAt(texture2d<float> paper, float2 p) {
    return paper.read(uint2(clamp(p, float2(0.0), float2(paper.get_width() - 1, paper.get_height() - 1))));
}

// How much of the footprint actually touches the paper at this pixel.
//
// `p` is in sim px whatever the target; `pt` is the paper there and `edge` half the width of an
// edge in sim px, so the same footprint can be laid down at any resolution.
static float stampContact(Stamp s, float2 p, float4 pt, float edge) {
    float d = teardrop(p, s.tipRoot.xy, s.tipRoot.zw, s.radii.x, s.radii.y);
    float grain = pt.g;

    // A wet brush floods the tooth of the paper and leaves a clean edge; only a drying brush on
    // rough paper catches the high points and leaves a ragged one. misc.x says how much.
    // On absorbent paper the edge of a wet stroke is drawn into the fibres as it is laid down,
    // so the body of the stroke shades off into its halo instead of ending in a hard line.
    float feather = s.extra.x;
    float cov = 1.0 - smoothstep(-edge - feather * 0.35, edge + feather, d + s.misc.x * ((grain - 0.5) * 4.0 + (pt.r - 0.4) * 3.0));

    // Coverage thins steadily with dryness. At 1 the wettest hairs still draw unbroken tracks,
    // so a fast dry stroke stays a stroke; only past that does the brush stop marking.
    float dry = s.radii.z;
    float t = 0.24 + 0.4 * dry - 0.55 * (1.0 - smoothstep(0.0, 0.12, dry));
    float soft = 0.035 + 0.03 * saturate(dry);
    // With no contact the mark is empty. With its entire mask below zero,
    // every hair carries ink: both grain and the original bristle noise are nonnegative.
    if (cov == 0.0 || t + soft < -1e-4) return cov;

    // Bristles: the tuft is many hairs, each carrying its own amount of ink. Their tracks stay
    // coherent along the stroke, and break up into 飞白 as the brush runs dry or moves fast.
    float2 axis = s.misc.zw;
    float lat = dot(p - s.tipRoot.zw, float2(-axis.y, axis.x)) / max(s.radii.y, 0.5);
    float hairs = 7.0 + s.radii.y * 0.5;
    // Distance along the stroke at this pixel rather than at the stamp, so that neighbouring
    // stamps agree about each hair and its track comes out continuous instead of beaded.
    float along = s.radii.w + dot(p - s.tipRoot.zw, axis);
    float bn = vnoise(float2(lat * hairs + s.misc.y * 31.0, along * 0.006));
    float bfine = vnoise(float2(lat * hairs * 3.3 + s.misc.y * 11.0, along * 0.02));
    float carry = 0.6 * bn + 0.4 * bfine;

    // The drier the brush, the more the hairs rather than the paper decide where ink lands.
    float hairShare = 0.62 + 0.2 * saturate(dry);
    float mask = smoothstep(t - soft, t + soft, hairShare * carry + (1.0 - hairShare) * grain);
    return cov * mask;
}

// The stroke in progress: every hair that touches leaves the paper as inked as the brush is
// wet, however long it lingers. Blended with max, so one stroke never builds on itself.
fragment float4 stamp_layer_frag(StampV in [[stage_in]],
                                 const device Stamp *stamps [[buffer(0)]],
                                 texture2d<float> paper [[texture(0)]]) {
    Stamp s = stamps[in.iid];
    return s.pigment * stampContact(s, in.pos.xy, paperAt(paper, in.pos.xy), 0.8);
}

struct FineU {
    float4 a; // fine px per sim px, share of the pigment that fixes where it lands, sim size
};

// The same footprint at display resolution: the pigment that fixes where the hairs touch keeps
// every hair mark and a crisp edge, while the part that travels with the water stays in the sim.
fragment float4 stamp_fine_frag(StampV in [[stage_in]],
                                const device Stamp *stamps [[buffer(0)]],
                                constant FineU &u [[buffer(1)]],
                                texture2d<float> paper [[texture(0)]],
                                sampler smp [[sampler(0)]]) {
    Stamp s = stamps[in.iid];
    float2 p = in.pos.xy / u.a.x;
    float4 pt = paper.sample(smp, p / u.a.zw);
    // The paper texture cannot show tooth finer than a sim pixel; add it.
    pt.g = mix(pt.g, vnoise(p * 2.9 + 41.0), 0.3);
    float c = stampContact(s, p, pt, 0.8 / u.a.x);
    return float4(s.pigment.rgb * u.a.y * c, c);
}

// Plain copy, used to fold a finished stroke into the sheet and to rescale saved detail.
fragment float4 copy_frag(FSOut in [[stage_in]], texture2d<float> src [[texture(0)]], sampler smp [[sampler(0)]]) {
    return src.sample(smp, in.uv);
}

// Rubbing out. The target is blended as `dst * (1 - alpha)`, so the alpha returned here is how
// much of the ink goes: a stretch of the rubber's path (a capsule), or everything inside the
// scissor rectangle for a whole cell.
struct EraseU {
    float4 seg;   // path a.xy, b.xy in target pixels
    float4 p;     // radius, feather, 0 path / 1 everything
};

static float eraseMask(float2 q, EraseU u) {
    if (u.p.z > 0.5) return 1.0;
    float2 ab = u.seg.zw - u.seg.xy;
    float t = saturate(dot(q - u.seg.xy, ab) / max(dot(ab, ab), 1e-6));
    float d = length(q - (u.seg.xy + ab * t));
    return 1.0 - smoothstep(u.p.x - u.p.y, u.p.x, d);
}

fragment StampOut erase_frag(FSOut in [[stage_in]], constant EraseU &u [[buffer(0)]]) {
    float m = eraseMask(in.pos.xy, u);
    StampOut o;
    o.wet = float4(0.0, 0.0, 0.0, m);
    o.dry = o.wet;
    return o;
}

fragment float4 erase_fine_frag(FSOut in [[stage_in]], constant EraseU &u [[buffer(0)]]) {
    return float4(0.0, 0.0, 0.0, eraseMask(in.pos.xy, u));
}

// Ink seeping out of a resting brush: adds up over time.
fragment StampOut stamp_frag(StampV in [[stage_in]],
                             const device Stamp *stamps [[buffer(0)]],
                             texture2d<float> paper [[texture(0)]]) {
    Stamp s = stamps[in.iid];
    float a = stampContact(s, in.pos.xy, paperAt(paper, in.pos.xy), 0.8);
    StampOut o;
    o.wet = float4(s.pigment.rgb * 0.2, s.pigment.a) * a;
    o.dry = float4(s.pigment.rgb * 0.8, 0.0) * a;
    return o;
}

// Moves what the stroke layer gained this frame onto the sheet.
fragment StampOut transfer_frag(FSOut in [[stage_in]],
                                texture2d<float> layer [[texture(0)]],
                                texture2d<float> done [[texture(1)]],
                                constant float4 &u [[buffer(0)]]) {
    uint2 p = uint2(in.pos.xy);
    float4 d = max(layer.read(p) - done.read(p), float4(0.0));
    StampOut o;
    // u.x fixes in the sim's own dry layer, u.y stays mobile; the rest lives in the detail layer.
    o.wet = float4(d.rgb * u.y, d.a);
    o.dry = float4(d.rgb * u.x, 0.0);
    return o;
}

// MARK: Capillary flow, evaporation, fixing

struct StepU {
    float4 a; // diffusion, pigment mobility, fibre capacity, evaporation per step
    float4 b; // fixing per step, settle everything (0/1), max water, unused
};

struct StepOut {
    float4 wet [[color(0)]];
    float4 dry [[color(1)]];
};

static StepOut stepPixel(int2 p, texture2d<float> wetT, texture2d<float> dryT,
                         texture2d<float> paper, constant StepU &u) {
    int2 hi = int2(wetT.get_width() - 1, wetT.get_height() - 1);
    float4 c = wetT.read(uint2(p));
    float4 dr = dryT.read(uint2(p));
    // Wet tiles include a halo for diffusion. An empty pixel can only receive
    // water from a neighbour above fibre capacity. Four gathers cover its 3×3
    // neighbourhood, including the clamped edges, without reading the fibres.
    if (all(c == 0.0)) {
        constexpr sampler waterSampler(coord::normalized, address::clamp_to_edge, filter::nearest);
        float2 uv = float2(p) / float2(hi + 1);
        float4 top = max(wetT.gather(waterSampler, uv, int2(0, 0), component::w),
                         wetT.gather(waterSampler, uv, int2(1, 0), component::w));
        float4 bottom = max(wetT.gather(waterSampler, uv, int2(0, 1), component::w),
                            wetT.gather(waterSampler, uv, int2(1, 1), component::w));
        if (all(max(top, bottom) <= u.a.z)) return { float4(0.0), dr };
    }
    float permC = paper.read(uint2(p)).r * 1.5;

    float K = u.a.x, mob = u.a.y, cap = u.a.z;
    float wc = c.a;
    float3 concC = c.rgb / max(wc, 1e-3);
    float exC = max(0.0, wc - cap);
    // Saturated fibres conduct far better than damp ones, which keeps the wet front compact
    // and ragged instead of fading out like a blur.
    float gC = min(0.15 + exC * 2.0, 1.3);

    const int2 offs[8] = { int2(1, 0), int2(-1, 0), int2(0, 1), int2(0, -1),
                           int2(1, 1), int2(-1, 1), int2(1, -1), int2(-1, -1) };
    float dW = 0.0;
    float3 dP = float3(0.0);
    for (int i = 0; i < 8; i++) {
        int2 q = clamp(p + offs[i], int2(0), hi);
        float4 n = wetT.read(uint2(q));
        float permN = paper.read(uint2(q)).r * 1.5;
        float k = K * (i < 4 ? 1.0 : 0.5) * 0.5 * (permC + permN);
        // Only water beyond what the fibres can hold moves, and only downhill.
        float exN = max(0.0, n.a - cap);
        float fin = k * min(0.15 + exN * 2.0, 1.3) * min(exN, max(0.0, n.a - wc));
        float fout = k * gC * min(exC, max(0.0, wc - n.a));
        dW += fin - fout;
        // Pigment only travels with a strong flow; the thin water at the front runs ahead clear,
        // which leaves a dark body with a paler halo.
        dP += mob * (fin * smoothstep(0.0, 0.1, exN) * n.rgb / max(n.a, 1e-3)
                     - fout * smoothstep(0.0, 0.1, exC) * concC);
    }

    float w = max(0.0, wc + dW);
    float3 pg = max(float3(0.0), c.rgb + dP);

    w = max(0.0, w - u.a.w * (0.7 + 0.3 * permC));
    float f = saturate(u.b.x + (1.0 - smoothstep(0.0, 0.05, w)) + u.b.y);
    if (u.b.y > 0.5) w = 0.0;

    StepOut o;
    o.dry = float4(dr.rgb + pg * f, dr.a);
    o.wet = float4(pg * (1.0 - f), min(w, u.b.z));
    return o;
}

fragment StepOut step_frag(FSOut in [[stage_in]], texture2d<float> wetT [[texture(0)]],
                           texture2d<float> dryT [[texture(1)]], texture2d<float> paper [[texture(2)]],
                           constant StepU &u [[buffer(0)]]) {
    return stepPixel(int2(in.pos.xy), wetT, dryT, paper, u);
}

kernel void wet_tile_step(texture2d<float> wetT [[texture(0)]], texture2d<float> dryT [[texture(1)]],
                          texture2d<float> paper [[texture(2)]],
                          texture2d<float, access::write> nextWet [[texture(3)]],
                          texture2d<float, access::write> nextDry [[texture(4)]],
                          constant StepU &u [[buffer(0)]], constant ushort2 *origins [[buffer(1)]],
                          device atomic_uint *inkGroups [[buffer(2)]],
                          uint3 id [[thread_position_in_grid]]) {
    uint2 p = uint2(origins[id.z]) + id.xy;
    uint2 size = uint2(wetT.get_width(), wetT.get_height());
    if (any(p >= size)) return;
    uint stride = (size.x + 15) / 16;
    uint2 group = p / 16;
    if (atomic_load_explicit(&inkGroups[group.y * stride + group.x], memory_order_relaxed) == 0) return;
    StepOut out = stepPixel(int2(p), wetT, dryT, paper, u);
    nextWet.write(out.wet, p);
    nextDry.write(out.dry, p);
    // Water moves at most one texel per step. Admit adjacent groups before
    // the next step reads this output. Flags only grow between sheet clears.
    uint2 lane = p % 16;
    if (out.wet.a > 0.0 && (any(lane == 0) || any(lane == 15))) {
        uint2 lo = (max(p, uint2(1)) - 1) / 16, hi = min(p + 1, size - 1) / 16;
        for (uint y = lo.y; y <= hi.y; y++)
            for (uint x = lo.x; x <= hi.x; x++)
                if (x != group.x || y != group.y)
                    atomic_store_explicit(&inkGroups[y * stride + x], 1u, memory_order_relaxed);
    }
}

// MARK: Presenting the sheet

struct CompU {
    float4 rect;       // sheet origin.xy, size.xy in target px
    float4 tint;       // paper rgb, fibre visibility
    float4 guide;      // style, rows, cols
    float4 guideColor; // rgb, alpha
    float4 hover;      // uv.xy, height 0…1, strength
    float4 misc;       // fleck strength, 0 plain / 1 with shadow / 2 no paper, aspect (w/h), guides on/off
    float4 copy;       // 字帖: centre uv.xy, size.xy in sheet widths
    float4 copy2;      // cos, sin of its turn, opacity (0 = none)
    float4 fineBounds, strokeBounds; // UV bounds that can sample nonzero detail
    float4 guideGrid;  // first cell's top left uv.xy, cell size uv.xy
    float4 guideGap;   // gap between cells uv.xy, decoration on (z), 斗方 diamond paper (w)
};

static float lineMask(float dist, float halfWidth) {
    return 1.0 - smoothstep(halfWidth - 0.6, halfWidth + 0.6, dist);
}

fragment float4 composite_frag(FSOut in [[stage_in]],
                               texture2d<float> wetT [[texture(0)]],
                               texture2d<float> dryT [[texture(1)]],
                               texture2d<float> paper [[texture(2)]],
                               texture2d<float> fineT [[texture(3)]],
                               texture2d<float> strokeT [[texture(4)]],
                               texture2d<float> copyT [[texture(5)]],
                               texture2d<float> decorT [[texture(6)]],
                               sampler smp [[sampler(0)]],
                               sampler mipSmp [[sampler(1)]],
                               constant CompU &u [[buffer(0)]]) {
    float2 fp = in.pos.xy;
    float2 uv = (fp - u.rect.xy) / u.rect.zw;

    // A 斗方: the paper is the square stood on its corner inside the sheet; round it is desk.
    bool diamond = u.guideGap.w > 0.5;
    float lift = u.rect.w * 0.006 + 3.0;
    float2 q = fp - float2(0.0, lift * 0.3);
    float cover = 1.0;
    if (diamond) {
        float2 c = abs(uv - 0.5);
        cover = saturate((0.5 - c.x - c.y) * min(u.rect.z, u.rect.w) + 0.5);
    }
    if (any(uv < 0.0) || any(uv > 1.0) || cover <= 0.0) {
        if (u.misc.y < 0.5 || u.misc.y > 1.5) return float4(0.0);
        float away;
        if (diamond) {
            // How far outside the diamond's edge, in pixels.
            float2 c = abs((q - u.rect.xy) / u.rect.zw - 0.5);
            away = max(0.0, c.x + c.y - 0.5) * min(u.rect.z, u.rect.w) * 0.70710678;
        } else {
            float2 dd = max(max(u.rect.xy - q, q - (u.rect.xy + u.rect.zw)), float2(0.0));
            away = length(dd);
        }
        // Dies away completely within the margin around the sheet, so the shadow is never cut
        // off by the edge of the view (which shows as a faint box on a pale desk).
        // Faint and wide: a sheet lying flat barely leaves the desk.
        float fade = 1.0 - smoothstep(0.0, 1.0, away / (lift * 2.3));
        float a = 0.09 * fade * fade * fade;
        return float4(0.0, 0.0, 0.0, a);
    }

    float4 pt = paper.sample(smp, uv);
    float4 wet = wetT.sample(smp, uv);
    float3 dry = dryT.sample(smp, uv).rgb;

    // Without the paper, the ink is worked out over white and the white is taken back out below.
    bool bare = u.misc.y > 1.5;
    float3 col = bare ? float3(1.0) : u.tint.rgb;
    if (!bare) {
        col *= 1.0 - u.tint.a * (0.045 * (pt.g - 0.5) + 0.028 * pt.b);
        col = mix(col, float3(0.93, 0.76, 0.38) * (0.85 + 0.3 * pt.g), pt.a * u.misc.x);
    }

    // The decoration (premultiplied) is printed on the paper, under everything else. It takes a
    // little of the paper's grain, as ink printed on it would.
    if (u.guideGap.z > 0.5 && !bare) {
        float4 d = decorT.sample(mipSmp, uv);
        float3 printed = d.rgb * (1.0 - u.tint.a * (0.05 * (pt.g - 0.5)));
        col = col * (1.0 - d.a) + printed;
    }

    // The copybook (premultiplied) lies on the paper, under the guides and the ink.
    if (u.copy2.z > 0.0 && !bare) {
        float2 p = (uv - u.copy.xy) * float2(1.0, 1.0 / u.misc.z);
        float2 q = float2(p.x * u.copy2.x + p.y * u.copy2.y, p.y * u.copy2.x - p.x * u.copy2.y) / u.copy.zw + 0.5;
        // Its edge, a pixel soft.
        float2 e = min(q, 1.0 - q) / max(fwidth(q), float2(1e-6));
        float k = saturate(min(e.x, e.y) + 0.5) * u.copy2.z;
        float4 c = copyT.sample(mipSmp, q);
        col = col * (1.0 - c.a * k) + c.rgb * k;
    }

    // Printed guides sit under the ink.
    float style = u.guide.x * u.misc.w;
    if (style > 0.5) {
        float2 n = float2(u.guide.z, u.guide.y); // cols, rows
        float2 sizePx = u.rect.zw;
        float2 cellPx = u.guideGrid.zw * sizePx;
        float2 gapPx = u.guideGap.xy * sizePx;
        float2 pitchPx = cellPx + gapPx;
        float2 rel = (uv - u.guideGrid.xy) * sizePx;
        float lw = max(0.6, min(cellPx.x, cellPx.y) * 0.006);
        // The cell this point belongs to: the nearest one, so lines at the outer edge and
        // either side of a gap are drawn whole.
        float2 idx = clamp(floor((rel + gapPx * 0.5) / pitchPx), 0.0, n - 1.0);
        float2 cp = rel - idx * pitchPx;
        if (all(cp >= -2.0 * lw) && all(cp <= cellPx + 2.0 * lw)) {
            float2 cu = clamp(cp / cellPx, 0.0, 0.9999);
            float border = min(min(abs(cp.x), abs(cellPx.x - cp.x)), min(abs(cp.y), abs(cellPx.y - cp.y)));
            if (any(cp < 0.0) || any(cp > cellPx)) {
                // Outside the cell: only the line itself, not the inside of the cell beyond it.
                float2 o = max(max(-cp, cp - cellPx), 0.0);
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
                float2 n1 = normalize(float2(cellPx.y, -cellPx.x));
                float2 n2 = normalize(float2(cellPx.y, cellPx.x));
                float diag = min(abs(dot(cp, n1)), abs(dot(cp - float2(0.0, cellPx.y), n2)));
                inner_ = max(inner_, lineMask(diag, lw * 0.6) * dashX);
            }
            if (style > 3.5 && style < 4.5) {
                float2 third = abs(fract(cu * 3.0 + 0.5) - 0.5) * cellPx / 3.0;
                inner_ = max(inner_, lineMask(third.x, lw * 0.6) * dashY);
                inner_ = max(inner_, lineMask(third.y, lw * 0.6) * dashX);
            }
            if (style > 4.5) {
                // 回宫格: a box in the middle, 0.62 of the cell, drawn solid.
                float2 q = abs(cp - cellPx * 0.5) - cellPx * 0.31;
                float box = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0);
                inner_ = max(inner_, lineMask(abs(box), lw * 0.7) / 0.6);
            }
            // Lines inside a cell stop at its edge, and do not run on into a gap.
            inner_ *= float(all(cp >= 0.0) && all(cp <= cellPx));
            float ga = max(line, inner_ * 0.6) * u.guideColor.a;
            col = mix(col, u.guideColor.rgb, ga);
        }
    }

    // Wet paper turns slightly translucent and darker; wet ink reads a touch deeper than dry.
    float wetness = bare ? 0.0 : saturate(wet.a * 1.6);
    col *= 1.0 - 0.07 * wetness;
    // Crisp detail. Shown smaller than it is stored, it is averaged over the pixel's footprint
    // so thin hair marks do not shimmer.
    float2 ratio = float2(fineT.get_width(), fineT.get_height()) / u.rect.zw;
    int taps = clamp(int(ceil(max(ratio.x, ratio.y) - 0.25)), 1, 4);
    float3 fine = float3(0.0);
    bool hasFine = all(uv >= u.fineBounds.xy) && all(uv <= u.fineBounds.zw);
    bool hasStroke = all(uv >= u.strokeBounds.xy) && all(uv <= u.strokeBounds.zw);
    if (hasFine || hasStroke) {
        for (int j = 0; j < taps; j++) {
            for (int i = 0; i < taps; i++) {
                float2 o = (float2(i, j) + 0.5) / float(taps) - 0.5;
                float2 q = uv + o / u.rect.zw;
                float3 fixed = hasFine ? fineT.sample(smp, q).rgb : float3(0.0);
                float3 current = hasStroke ? strokeT.sample(smp, q).rgb : float3(0.0);
                fine += fixed + current;
            }
        }
        fine /= float(taps * taps);
    }
    float3 density = dry + fine + wet.rgb * 1.12;
    // Ink piles up to an opaque film rather than darkening without limit.
    float peak = max(density.r, max(density.g, density.b));
    density *= peak > 1e-4 ? 3.1 * (1.0 - exp(-peak * 1.6 / 3.1)) / peak : 1.0;
    col *= exp(-density);

    if (bare) {
        // The least see-through cover that gives this colour over white (straight alpha).
        float a = 1.0 - min(col.r, min(col.g, col.b));
        return float4(a > 1e-4 ? saturate((col - (1.0 - a)) / a) : float3(0.0), a * cover);
    }

    // Shadow of the hovering brush tip.
    if (u.hover.w > 0.0) {
        float2 d = (uv - u.hover.xy) * float2(u.misc.z, 1.0);
        float rad = 0.012 + 0.03 * u.hover.z;
        col *= 1.0 - u.hover.w * 0.3 * (1.0 - u.hover.z * 0.6) * exp(-dot(d, d) / (rad * rad));
    }

    // Soft light falling across the desk.
    col *= 0.97 + 0.05 * (1.0 - uv.y) - 0.02 * uv.x;
    return float4(col, cover);
}
