//
//  File: floating_color_source_over.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef FLOATING_COLOR_SOURCE_OVER_HLSLI
#define FLOATING_COLOR_SOURCE_OVER_HLSLI

#include "half_rounding.hlsli"

float4 floatingColorSourceOver(float4 color, float4 inputColor)
{
    float4 source = roundColorHalf(color);
    float4 destination = roundColorHalf(inputColor);
    float inverseAlpha = round_to_half_rte(1.0 - source.a);

    // The product of Half operands is exact in Float. TwoSum keeps
    // the residual even when extended colors have opposite signs.
    precise float4 product = destination * inverseAlpha;
    precise float4 sum = product + source;
    precise float4 part = sum - product;
    precise float4 residual = (product - (sum - part)) + (source - part);

    // A rounded Float midpoint can lose the direction of the final
    // conversion to Half. Keep the low bit odd only for inexact sums.
    uint4 bits = asuint(sum);
    uint4 inexact = uint4(residual != 0.0) & uint4((bits & 0x7f800000u) != 0x7f800000u);
    uint4 decrease = ((bits ^ asuint(residual)) >> 31) & inexact;
    return roundColorHalf(asfloat((bits - decrease) | inexact));
}

#endif
