//
//  File: primitive_blend_color.rte16.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define HARD_COVERAGE
#ifdef COLOR_BLEND_MASKED
// Use the same rounded derivative threshold as an unmasked hard stroke.
#define COLOR_HARD_HALF_THRESHOLD
#endif
#define SEPARATE_COVERAGE_ALPHA
#define COLOR_BLEND_FUNCTION
#define primitive_color primitive_blend_shape
#include "primitive_color.rte16.p16c.frag.hlsl"

#ifdef COLOR_BLEND_HALF
#define BLEND_VALUE half
#define BLEND_VALUE3 half3
#define BLEND_VALUE4 half4
#else
#define BLEND_ROUND(value) f16tof32(f32tof16(value))
#endif
#include "color_blend.hlsli"

[[vk::input_attachment_index(0)]] [[vk::binding(7, 0)]] SubpassInput<float4> colorInput;
#ifdef COLOR_BLEND_MASKED
#ifndef COLOR_BLEND_HALF
#include "half_rounding.hlsli"
#endif
[[vk::input_attachment_index(1)]] [[vk::binding(8, 0)]] SubpassInput<float2> clipInput;
#endif

float4 primitive_blend_color(FragmentInput input) : SV_Target0
{
    FragmentInput shape = input;
    shape.color = float4(1.0, 1.0, 1.0, 1.0);
    float coverage = roundHalf(primitive_blend_shape(shape).r * roundHalf(constants.shapeAlpha));
#ifdef COLOR_BLEND_MASKED
    coverage = roundHalf(coverage * roundHalf(clipInput.SubpassLoad().r));
#endif
    BLEND_VALUE4 source = BLEND_ROUND(BLEND_VALUE4(input.color));
    BLEND_VALUE4 target = BLEND_ROUND(BLEND_VALUE4(colorInput.SubpassLoad()));
    BLEND_VALUE4 blended = compose_color(constants.blendFunction, source, target);
#if defined(COLOR_BLEND_MASKED) && !defined(COLOR_BLEND_HALF)
    // Preserve both stores. A Half mix can land on the opposite side of
    // an 8-bit midpoint from the Float value used to compute it.
    float4 mixed = roundColorHalf(lerp(target, blended, coverage));
    return round(saturate(mixed) * 255.0) / 255.0;
#else
    return BLEND_ROUND(lerp(target, blended, BLEND_VALUE(coverage)));
#endif
}
