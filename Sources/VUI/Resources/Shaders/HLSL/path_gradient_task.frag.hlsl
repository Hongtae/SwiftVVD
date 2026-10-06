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

struct GradientOutput { float4 color : COLOR_OUTPUT; float4 coverage : SV_Target1; };
GradientOutput path_gradient_task(GradientInput input) {
    uint fill = paint.state >> 16;
    float winding = abs(accumulator.SubpassLoad().y);
    float coverage;
    if (((paint.state >> 6) & 31) == 17) {
        float part = h(frac(winding));
        float whole = h(winding - part);
        coverage = uint(whole) & 1 ? h(1 - part) : part;
    } else coverage = saturate(winding);
    float4 color = gradientColor(gradientValue(input.coordinate, (fill >> 3) & 15), fill);
    uint2 pixel = uint2(input.position.xy) & 31u;
    uint noise = noiseSamples[pixel.y * 32 + pixel.x];
    float3 n = h(float3((noise >> 16) & 255, (noise >> 8) & 255, noise & 255) / 255.0);
    float3 offset = h(mad(n, f16tof32(0x2004), f16tof32(0x9c04)));
    color.rgb = h(mad(offset, color.a, color.rgb));
    GradientOutput result;
    result.color = h(color * coverage);
    result.coverage = 0;
    return result;
}
