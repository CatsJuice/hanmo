#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// The welcome page's "Hanmo" is drawn flat, as clean shapes in shades of one ink. This makes
// ink on paper of it: the paper's grain pulls the edges about a little, the ink lies in the
// paper's tooth and not evenly over it, and where it is black and wet it shines.
//
// Everything is worked out in the writing's own measure (the height of a small letter), not
// in points on the screen, so that it stays on the paper as the page is drawn back from.

static float heroHash(float2 p) {
    float3 q = fract(float3(p.xyx) * float3(0.1031, 0.1030, 0.0973));
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

static float heroNoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(heroHash(i), heroHash(i + float2(1, 0)), u.x),
               mix(heroHash(i + float2(0, 1)), heroHash(i + float2(1, 1)), u.x), u.y);
}

// How much ink there is at a point of the layer: 0 on bare paper, 1 where it is black.
static float heroInkAt(SwiftUI::Layer layer, float2 at) {
    half4 c = layer.sample(at);
    return clamp(float(c.a) - dot(float3(c.rgb), float3(0.299, 0.587, 0.114)), 0.0, 1.0);
}

[[ stitchable ]] half4 heroInk(float2 position, SwiftUI::Layer layer, float2 centre, float scale, float2 middle) {
    float2 p = (position - centre) / scale + middle;

    // The paper is not flat: broad cockles, and the fibres under them.
    float2 broad = float2(heroNoise(p * 2.6), heroNoise(p * 2.6 + 31.7)) - 0.5;
    float2 fibre = float2(heroNoise(p * 19.0 + 7.1), heroNoise(p * 19.0 + 53.9)) - 0.5;
    float2 tooth = float2(heroNoise(p * 70.0 + 3.3), heroNoise(p * 70.0 + 91.2)) - 0.5;
    float2 at = position + (broad * 0.022 + fibre * 0.009 + tooth * 0.004) * scale;

    float ink = heroInkAt(layer, at);

    // Light from above and to the left: the wet edge that faces it catches it.
    float reach = clamp(0.016 * scale, 0.75, 6.0);
    float right = heroInkAt(layer, at + float2(reach, 0)), left = heroInkAt(layer, at - float2(reach, 0));
    float below = heroInkAt(layer, at + float2(0, reach)), above = heroInkAt(layer, at - float2(0, reach));
    float wet = smoothstep(0.82, 0.97, max(max(right, left), max(below, above)));
    float facing = clamp((right - left) * 0.6 + (below - above) * 0.8, 0.0, 1.0);
    float shine = wet * smoothstep(0.75, 1.0, ink) * facing;
    // And the body of it, unevenly: pools of wet among what has begun to dry.
    float pool = heroNoise(p * 3.3 + 11.0) * 0.6 + heroNoise(p * 9.0 + 5.0) * 0.4;
    shine = shine * 0.28 + wet * smoothstep(0.9, 1.0, ink) * smoothstep(0.42, 0.78, pool) * 0.15;

    // Grain: the ink sits in the paper's tooth. Thin ink shows it most.
    float fine = heroNoise(p * 170.0) * 0.55 + heroNoise(p * 75.0 + 4.0) * 0.45;
    // Here and there a pit in the paper that the ink did not reach the bottom of.
    float speck = smoothstep(0.8, 0.9, heroNoise(p * 110.0 + 17.0));
    float thin = 1.0 - ink;
    float grain = (0.06 + 0.55 * thin) * fine + speck * (0.07 + 0.45 * thin);
    float amount = clamp(ink * (1.0 - grain) * (1.0 - shine), 0.0, 1.0);

    float3 colour = float3(0.035, 0.035, 0.04);
    return half4(half3(colour * amount), half(amount));
}
