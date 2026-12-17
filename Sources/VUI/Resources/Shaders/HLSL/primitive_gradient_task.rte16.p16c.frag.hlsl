//
//  File: primitive_gradient_task.rte16.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef COLOR_OUTPUT
#define COLOR_OUTPUT SV_Target0
#endif
#include "primitive_gradient_task.hlsli"
#include "gradient_paint.hlsli"
#include "gradient_raster_coordinates.hlsli"
#include "primitive_distance.hlsli"
[[vk::input_attachment_index(1)]] [[vk::binding(7, 0)]] SubpassInput<float2> accumulator;

#ifdef GRADIENT_BLEND
#ifdef GRADIENT_BLEND_HALF
#define BLEND_VALUE half
#define BLEND_VALUE3 half3
#define BLEND_VALUE4 half4
#else
#define BLEND_ROUND(value) f16tof32(f32tof16(value))
#endif
#include "color_blend.hlsli"
[[vk::input_attachment_index(0)]] [[vk::binding(8, 0)]] SubpassInput<float4> colorInput;
#endif

float cubicCoverage(float t) { return halfColor(halfColor(t * t) * halfColor(mad(t, -2, 3))); }
float primitiveCoverage(float2 p) {
    uint kind = (paint.state >> 6) & 15;
    if (kind == 1) return 1;
    float value;
    if (kind == 11) {
        float2 footprint = fwidth(p);
        float2 lower = max(mad(-footprint, 0.5, p), -paint.edges);
        float2 upper = min(mad(footprint, 0.5, p), paint.edges);
        float2 overlap = max(upper - lower, 0);
        value = halfColor(saturate((overlap.x * overlap.y) / (footprint.x * footprint.y)));
    } else {
        float d = primitiveDistance(kind, p, paint.edges, paint.radii);
        if ((paint.state & 4096) != 0) d = abs(d) - paint.strokeRadius;
        float width = fwidth(d);
        if ((paint.state & 1024) != 0) {
            // The strict comparison keeps the full distance and rounds the
            // derivative and its half-width separately at the hard edge.
            float a = round_to_half_rte(round_to_half_rte(width) * 0.5);
            value = d < a ? 1 : 0;
        } else {
            float a = halfColor(halfColor(width) * 0.5);
            value = cubicCoverage(saturate(halfColor(halfColor(a - halfColor(d)) / halfColor(a + a))));
        }
    }
    return halfColor(value * f16tof32(paint.alpha));
}
float4 primitive_gradient_task(GradientInput input) : COLOR_OUTPUT {
    uint fill = paint.state >> 16;
    uint kind = (fill >> 3) & 15;
    float2 coordinate = input.coordinate;
    if (kind == 6 && paint.parameter2 == 1)
        coordinate = gradientRasterCoordinate(input.position.xy, coordinate);
    float4 color = gradientColor(gradientValue(coordinate, kind), fill);
    uint2 pixel = uint2(input.position.xy) & 31u;
    uint noise = noiseSamples[pixel.y * 32 + pixel.x];
    float3 n = halfColor(float3((noise >> 16) & 255, (noise >> 8) & 255, noise & 255) / 255.0);
    float3 offset = halfColor(mad(n, f16tof32(0x2004), f16tof32(0x9c04)));
    color.rgb = halfColor(mad(offset, color.a, color.rgb));
    float coverage = primitiveCoverage(input.primitivePosition);
    if ((paint.blendState & 16384) != 0) coverage = halfColor(coverage * accumulator.SubpassLoad().x);
#ifdef GRADIENT_BLEND
    BLEND_VALUE4 source = BLEND_VALUE4(color);
    BLEND_VALUE4 target = BLEND_ROUND(BLEND_VALUE4(colorInput.SubpassLoad()));
    BLEND_VALUE4 blended = compose_color(paint.blendState >> 16, source, target);
    return BLEND_ROUND(lerp(target, blended, BLEND_VALUE(coverage)));
#else
    return halfColor(color * coverage);
#endif
}
