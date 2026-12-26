// The new-sheet effect: the old sheet crumpled into a ball, the new one unrolled onto the desk.
// SwiftUI layer effects; apps/web/src/desk/paperSwap.ts carries the same two in GLSL.
#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

static float2 swapHash(float2 p) {
    p = float2(dot(p, float2(127.1, 311.7)), dot(p, float2(269.5, 183.3)));
    return fract(sin(p) * 43758.5453);
}

/// How far from the centre the edge of an `hs`-half-sized rectangle lies along `dir`.
static float rectReach(float2 dir, float2 hs) {
    float2 a = abs(dir);
    return min(hs.x / max(a.x, 1e-4), hs.y / max(a.y, 1e-4));
}

/// Nearest and second-nearest distances to the jittered cell centres around `q`, and the
/// nearest cell.
static float4 swapCells(float2 q) {
    float2 g = floor(q), f = fract(q);
    float d1 = 8, d2 = 8;
    float2 cell = g;
    for (int j = -1; j <= 1; j++) {
        for (int i = -1; i <= 1; i++) {
            float2 o = float2(i, j);
            float2 r = o + swapHash(g + o) - f;
            float d = dot(r, r);
            if (d < d1) {
                d2 = d1;
                d1 = d;
                cell = g + o;
            } else if (d < d2) {
                d2 = d;
            }
        }
    }
    return float4(sqrt(d1), sqrt(d2), cell);
}

/// Height of crumpled paper at `q`: three octaves of creases, each crease line between two
/// cells a ridge or a valley at random, the facets between them nearly flat.
static float crumpleHeight(float2 q) {
    float h = 0, amp = 1, f = 1;
    for (int o = 0; o < 3; o++) {
        float4 c = swapCells(q * f + float(o) * 17.0);
        float side = swapHash(c.zw + 3.3).x < 0.5 ? -1.0 : 1.0;
        h += amp * side * (c.y - c.x);
        amp *= 0.42;
        f *= 2.1;
    }
    return h;
}

/// The sheet in `layer` crumpled `t` (0 flat … 1 a ball) of the way, about its centre.
/// The ball ends 0.42 of the half short side across.
[[ stitchable ]] half4 paperCrumple(float2 pos, SwiftUI::Layer layer, float2 size, float t, float seed) {
    float2 hs = size * 0.5;
    float m = min(hs.x, hs.y);
    if (m < 1.0) return half4(0);
    float e = t * t * (3 - 2 * t);
    float2 p = pos - hs;
    float rho = length(p);
    float2 dir = rho > 1e-3 ? p / rho : float2(1, 0);
    float phi = atan2(dir.y, dir.x);
    float ballR = m * 0.42;

    // A lumpy outline, jagged while the paper is half folded.
    float lump = 0.09 * sin(3 * phi + seed * 6.1) + 0.06 * sin(5 * phi + seed * 2.3) + 0.04 * sin(9 * phi + seed * 4.7);
    float jag = 0.04 * sin(17 * phi + seed * 9.0) + 0.025 * sin(29 * phi + seed * 3.0) + 0.015 * sin(53 * phi + seed);
    float reach = rectReach(dir, hs);
    float edge = mix(reach, ballR * (1 + lump + 0.6 * jag), e) + m * jag * 0.6 * sin(M_PI_F * e);
    if (rho > edge + 1) return half4(0);
    float s = min(rho / edge, 1.0);

    // The creases, in a frame that shrinks with the paper, finer as it is squeezed tighter.
    float scale = mix(m, ballR, e);
    float2 q = p / scale * mix(1.3, 1.9, e) + seed * 7.0;
    const float eps = 0.015;
    float h = crumpleHeight(q);
    float2 slope = float2(crumpleHeight(q + float2(eps, 0)) - h, crumpleHeight(q + float2(0, eps)) - h) / eps;

    // Where on the flat sheet this bit comes from: wound towards the middle, and pushed about
    // by the folds, so the writing breaks and bends at the creases.
    float twist = e * 0.8 * (1 - s);
    float sn = sin(twist), cs = cos(twist);
    float2 rd = float2(dir.x * cs - dir.y * sn, dir.x * sn + dir.y * cs);
    float2 src = hs + rd * s * rectReach(rd, hs) + e * m * (0.025 * slope + 0.3 * float2(h, -h));
    src = clamp(src, float2(1), size - 1);
    half4 c = layer.sample(src);

    // Light from the top left on a ball whose surface is the creased height field: sharp
    // light and shade either side of each crease, a glint on the ridges, darker round the rim.
    float dome = sqrt(max(0.0, 1 - s * s));
    float3 ball = normalize(float3(p / edge, dome + 0.15));
    float3 n = normalize(mix(float3(0, 0, 1), ball, e) + float3(-slope * 0.32 * e, 0));
    float3 l = normalize(float3(-0.45, -0.6, 0.9));
    float lit = saturate(dot(n, l));
    float glint = pow(saturate(dot(reflect(-l, n), float3(0, 0, 1))), 18.0);
    float shade = mix(1.0, 0.56 + 0.56 * lit + 0.12 * glint, e);
    shade *= mix(1.0, 0.76 + 0.24 * smoothstep(0.0, 0.4, dome), e);
    float a = saturate(edge - rho + 0.5);
    return half4(c.rgb * half(shade), c.a) * half(a);
}

/// The sheet in `layer` (drawn `pad` below the top of the view) unrolled `t` of the way down
/// from a roll of radius `r0` at its top edge. The roll thins as it gives out paper.
[[ stitchable ]] half4 paperUnroll(float2 pos, SwiftUI::Layer layer, float2 size, float pad, float t, float r0) {
    float h = size.y;
    if (h < 1.0) return half4(0);
    float y = pos.y - pad;
    float d = h * t;
    float rest = h - d;
    if (rest > 0.5) {
        float r = max(2.5, r0 * sqrt(rest / h));
        float u = (y - d) / r;
        if (abs(u) <= 1) {
            // Round the roll from where it meets the desk: the upper half is what shows, and
            // the outermost turn, the one unwinding, is on top.
            float as = asin(u);
            float top = M_PI_F - as;
            float most = rest / r;
            float th = top <= most ? top : (as >= 0 && as <= most ? as : -1);
            if (th >= 0) {
                half4 c = layer.sample(float2(pos.x, pad + d + r * th));
                float ny = sin(th), nz = -cos(th);
                float lit = saturate(-0.35 * ny + 0.94 * nz);
                float shade = 0.5 + 0.55 * lit + 0.12 * pow(lit, 24.0);
                return half4(c.rgb * half(shade), c.a);
            }
        }
    }
    if (y >= 0 && y < d) return layer.sample(pos);
    return half4(0);
}

// A ripple crossing the Pro card in Settings, as on still ink touched at `origin`: the card
// is seen through the moving surface, lighter on the near face of each ring and darker on
// the far one. `t` is seconds since the touch.
[[ stitchable ]] half4 inkRipple(float2 pos, SwiftUI::Layer layer, float2 size, float2 origin, float t,
                                 float amplitude, float frequency, float decay, float speed) {
    float2 d = pos - origin;
    float dist = length(d);
    // The ring reaches a point later the further out it is, then rings down there.
    float local = max(0.0, t - dist / speed);
    float amount = amplitude * sin(frequency * local) * exp(-decay * local);
    float2 n = dist > 0.001 ? d / dist : float2(0.0);
    // Never past the card's own edge, where there is nothing to see.
    float2 at = clamp(pos + amount * n, float2(0.5), size - 0.5);
    half4 c = layer.sample(at);
    c.rgb += half(0.22 * amount / max(amplitude, 0.001)) * c.a;
    return c;
}
