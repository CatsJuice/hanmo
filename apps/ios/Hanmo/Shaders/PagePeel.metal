#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// One page of the welcome taken up off the next like a sheet of paper, from a corner: it
// lifts along a crease that runs across it, rolls up round a cylinder lying along the crease,
// and what has gone over the top lies back, face down, on the part not yet lifted. Seen from
// straight above.
//
// `corner` is the corner it is taken up by, in the layer's points, and `progress` 0…1 how
// far the crease has gone toward the corner across from it.
static bool peelOn(float2 p, float2 size) {
    return p.x >= 0.0 && p.y >= 0.0 && p.x <= size.x && p.y <= size.y;
}

// The back of the sheet: paper, lit from the side the crease is going to.
static half4 peelBack(float light) {
    float3 paper = float3(0.972, 0.966, 0.952);
    return half4(half3(paper * light), 1.0);
}

// The page is handed in as a picture, `page`, and drawn over a plain layer of its size: what
// is drawn at a point comes from far off across the page, further than a layer may be read.
[[ stitchable ]] half4 pagePeel(float2 position, half4 color, float2 size, float2 corner, float progress, texture2d<half> page) {
    constexpr sampler linear(address::clamp_to_edge, filter::linear);
    const float pi = 3.14159265;
    float2 across = (size - corner) - corner;
    float extent = length(across);
    float2 dir = across / max(extent, 1.0);
    float radius = extent * mix(0.05, 0.1, progress);
    float fold = progress * (extent + radius * 1.5);
    float along = dot(position - corner, dir);
    float x = along - fold;
    float lifted = min(1.0, progress * 10.0);

    if (x > 0.0) {
        // Not yet lifted. What has gone over lies on it here, as far as there is any.
        float2 over = position - dir * (2.0 * x + pi * radius);
        if (peelOn(over, size)) {
            return peelBack(0.9 + 0.07 * (1.0 - exp(-x / (radius * 1.2))));
        }
        half4 c = page.sample(linear, position / size);
        // The shade of what lies over it and of the roll.
        float2 near = position - dir * (2.0 * max(x - radius * 0.55, 0.0) + pi * radius);
        float shade = peelOn(near, size) ? 0.2 * (1.0 - smoothstep(0.0, radius * 0.55, x - 0.0)) + 0.1 : 0.0;
        shade = max(shade, 0.26 * exp(-x / (radius * 0.7)));
        return half4(c.rgb * half(1.0 - shade * lifted), c.a);
    }
    if (x > -radius) {
        float angle = asin(clamp(-x / radius, 0.0, 1.0));
        // The top of the roll: the back of the sheet.
        float2 top = position + dir * (-x - radius * (pi - angle));
        if (peelOn(top, size)) {
            float light = 0.74 + 0.24 * cos(angle) + 0.1 * exp(-pow((angle - 0.75) * 3.2, 2.0));
            return peelBack(min(light, 1.03));
        }
        // Under it, the face of the sheet where it turns up.
        float2 low = position + dir * (-x - radius * angle);
        if (peelOn(low, size)) {
            half4 c = page.sample(linear, low / size);
            return half4(c.rgb * half(0.92 - 0.5 * angle / (pi * 0.5)), c.a);
        }
    }
    // Lifted and gone: the page underneath, in the shade of the roll close to it.
    float gap = max(-x - radius, 0.0);
    float shade = 0.3 * exp(-gap / (radius * 0.9)) * lifted;
    return half4(0.0, 0.0, 0.0, half(shade));
}
