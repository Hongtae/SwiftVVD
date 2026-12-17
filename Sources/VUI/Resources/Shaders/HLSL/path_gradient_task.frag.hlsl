//
//  File: path_gradient_task.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef COLOR_OUTPUT
#define COLOR_OUTPUT SV_Target0
#endif

#include "path_gradient_task.hlsli"
#include "gradient_paint.hlsli"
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

struct GradientOutput { float4 color : COLOR_OUTPUT; float4 coverage : SV_Target1; };
GradientOutput path_gradient_task(GradientInput input) {
    uint fill = paint.state >> 16;
    float2 previous = accumulator.SubpassLoad();
    float winding = abs(previous.y);
    float coverage;
    if (((paint.state >> 6) & 3) == 0) {
        coverage = previous.y;
    } else if (((paint.state >> 6) & 31) == 17) {
        float part = halfColor(frac(winding));
        float whole = halfColor(winding - part);
        coverage = uint(whole) & 1 ? halfColor(1 - part) : part;
    } else coverage = saturate(winding);
    float4 color = gradientColor(gradientValue(input.coordinate, (fill >> 3) & 15), fill);
    uint2 pixel = uint2(input.position.xy) & 31u;
    uint noise = noiseSamples[pixel.y * 32 + pixel.x];
    float3 n = halfColor(float3((noise >> 16) & 255, (noise >> 8) & 255, noise & 255) / 255.0);
    float3 offset = halfColor(mad(n, f16tof32(0x2004), f16tof32(0x9c04)));
    color.rgb = halfColor(mad(offset, color.a, color.rgb));
    GradientOutput result;
#ifdef GRADIENT_BLEND
    if (paint.flags & 1) {
        coverage = halfColor(coverage * previous.x);
    }
    BLEND_VALUE4 source = BLEND_VALUE4(color);
    if (paint.flags & 4) {
        BLEND_VALUE4 target = BLEND_ROUND(BLEND_VALUE4(colorInput.SubpassLoad()));
        BLEND_VALUE4 blended = compose_color(paint.blendFunction, source, target);
        result.color = BLEND_ROUND(lerp(target, blended, BLEND_VALUE(coverage)));
    } else {
        result.color = BLEND_ROUND(source * BLEND_VALUE(coverage));
    }
#else
    result.color = halfColor(color * coverage);
#endif
    result.coverage = 0;
    return result;
}
