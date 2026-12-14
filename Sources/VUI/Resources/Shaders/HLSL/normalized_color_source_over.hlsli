//
//  File: normalized_color_source_over.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef NORMALIZED_COLOR_SOURCE_OVER_HLSLI
#define NORMALIZED_COLOR_SOURCE_OVER_HLSLI

#include "half_rounding.hlsli"

float4 roundColorHalf(float4 v)
{
    return float4(round_to_half_rte(v.r), round_to_half_rte(v.g),
                  round_to_half_rte(v.b), round_to_half_rte(v.a));
}

// Fixed-function source-over with a Half output rounds the destination and
// the inverse source alpha before the multiply-add, then rounds the sum.
float4 normalizedColorSourceOver(float4 color, float4 inputColor)
{
    float4 source = saturate(roundColorHalf(color));
    float4 destination = roundColorHalf(inputColor);
    float inverseAlpha = round_to_half_rte(1.0 - source.a);
    // The product of two Half values is exact in Float32. Recover the sum's
    // residual with Fast2Sum so a Float32 midpoint cannot double-round to Half.
    precise float4 product = destination * inverseAlpha;
    precise float4 sum = product + source;
    precise float4 residual = min(product, source) - (sum - max(product, source));
    // All operands are nonnegative. Round an inexact sum to an odd Float32
    // significand before the final round-to-nearest Half conversion.
    uint4 lower = asuint(sum) - uint4(residual < 0.0);
    float4 blended = roundColorHalf(asfloat(lower | uint4(residual != 0.0)));
    return round(saturate(blended) * 255.0) / 255.0;
}

#endif
