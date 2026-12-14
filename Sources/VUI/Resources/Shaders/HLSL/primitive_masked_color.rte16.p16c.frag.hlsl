//
//  File: primitive_masked_color.rte16.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef COLOR_OUTPUT
#define COLOR_OUTPUT SV_Target0
#endif

#define HARD_COVERAGE
#define primitive_color primitive_masked_shape
#include "primitive_color.rte16.p16c.frag.hlsl"

[[vk::input_attachment_index(1)]] [[vk::binding(7, 0)]] SubpassInput<float2> clipInput;

#ifdef MASKED_COLOR_SOURCE_OVER
#include "normalized_color_source_over.hlsli"
[[vk::input_attachment_index(0)]] [[vk::binding(8, 0)]] SubpassInput<float4> destination;
#elif defined(MASKED_COLOR_CLEAR_STORE)
#include "half_rounding.hlsli"
[[vk::input_attachment_index(2)]] [[vk::binding(8, 0)]] SubpassInput<float4> destination;
#endif

#ifndef MASKED_OUTPUT_TYPE
#define MASKED_OUTPUT_TYPE float4
#endif

MASKED_OUTPUT_TYPE primitive_masked_color(FragmentInput input) : COLOR_OUTPUT
{
    FragmentInput shape = input;
    shape.color = float4(1.0, 1.0, 1.0, 1.0);
    float2 mask = clipInput.SubpassLoad();
    float coverage = roundHalf(primitive_masked_shape(shape).r * roundHalf(mask.r));
#ifdef MASKED_COLOR_SOURCE_OVER
    return normalizedColorSourceOver(input.color * coverage, destination.SubpassLoad());
#elif defined(MASKED_COLOR_CLEAR_STORE)
    float4 product = input.color * coverage;
    float4 source = float4(round_to_half_rte(product.r), round_to_half_rte(product.g),
                           round_to_half_rte(product.b), round_to_half_rte(product.a));
    // Preserve Half rounding before quantizing source-over on clear.
    if (all(destination.SubpassLoad() == 0.0)) {
        source = round(saturate(source) * 255.0) / 255.0;
    }
    return source;
#else
    return MASKED_OUTPUT_TYPE(f16tof32(f32tof16(input.color * coverage)));
#endif
}
