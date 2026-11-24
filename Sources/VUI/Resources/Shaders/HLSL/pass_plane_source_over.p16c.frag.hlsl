//
//  File: pass_plane_source_over.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "pass_plane.frag.hlsl"

[[vk::input_attachment_index(0)]] [[vk::binding(7, 0)]] SubpassInput<float4> colorInput;

// Fixed-function source-over with a Half output rounds the destination and
// the inverse source alpha before the multiply-add, then rounds the sum.
float4 pass_plane_source_over() : SV_Target0
{
    float4 source = saturate(f16tof32(f32tof16(pass_plane())));
    float4 destination = f16tof32(f32tof16(colorInput.SubpassLoad()));
    float inverseAlpha = f16tof32(f32tof16(1.0 - source.a));
    // The product of two Half values is exact in Float32. Recover the sum's
    // residual with Fast2Sum so a Float32 midpoint cannot double-round to Half.
    precise float4 product = destination * inverseAlpha;
    precise float4 sum = product + source;
    precise float4 residual = min(product, source) - (sum - max(product, source));
    // All operands are nonnegative. Round an inexact sum to an odd Float32
    // significand before the final round-to-nearest Half conversion.
    uint4 lower = asuint(sum) - uint4(residual < 0.0);
    return f16tof32(f32tof16(asfloat(lower | uint4(residual != 0.0))));
}
