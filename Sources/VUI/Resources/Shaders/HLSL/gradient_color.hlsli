//
//  File: gradient_color.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef GRADIENT_COLOR_HLSLI
#define GRADIENT_COLOR_HLSLI

#include "half_rounding.hlsli"

// Gradient interpolation rounds each intermediate to binary16 nearest-even.
// Implicit packing can instead round toward zero and change the later
// perceptual conversion, especially where its color terms cancel.
float halfColor(float value) { return round_to_half_rte(value); }
float4 halfColor(float4 value)
{
    // For subnormals the binary16 spacing is exactly 2^-24.
    // Scaling by powers of two keeps that rounding in binary32.
    uint4 bits = asuint(value);
    uint4 magnitude = bits & 0x7fffffffu;
    uint4 normal = (magnitude + 0xfffu + ((magnitude >> 13) & 1u)) & 0xffffe000u;
    normal = select(normal >= 0x47800000u, 0x7f800000u, normal);
    float4 small = asfloat(min(magnitude, 0x38800000u));
    uint4 subnormal = asuint(round(small * 16777216.0) * 5.960464477539063e-8);
    uint4 result = select(magnitude < 0x38800000u, subnormal, normal);
    result = select(magnitude >= 0x7f800000u, magnitude, result);
    return asfloat((bits & 0x80000000u) | result);
}
float3 halfColor(float3 value)
{
    return halfColor(float4(value, 0.0)).xyz;
}

#endif
