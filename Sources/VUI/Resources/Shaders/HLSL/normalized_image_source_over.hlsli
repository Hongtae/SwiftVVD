//
//  File: normalized_image_source_over.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef NORMALIZED_IMAGE_SOURCE_OVER_HLSLI
#define NORMALIZED_IMAGE_SOURCE_OVER_HLSLI

#include "half_rounding.hlsli"

float4 roundImageBlendHalf(float4 value)
{
    return float4(round_to_half_rte(value.r), round_to_half_rte(value.g),
                  round_to_half_rte(value.b), round_to_half_rte(value.a));
}

float4 normalizedImageSourceOverHalf(float4 source, float4 destination)
{
    source = saturate(source);
    float inverseAlpha = round_to_half_rte(1.0 - source.a);
    // Keep the rounded destination product separate from the Half addition.
    float4 product = roundImageBlendHalf(roundImageBlendHalf(destination) * inverseAlpha);
    return round(saturate(roundImageBlendHalf(source + product)) * 255.0) / 255.0;
}

float4 normalizedImageSourceOverWide(float4 source, float4 destination)
{
    source = saturate(source);
    precise float4 product = destination * (1.0 - source.a);
    precise float4 blended = source + product;
    // Quantize the Float32 sum directly. A rounded Float32 multiplication
    // by 255 can land on a midpoint that the original sum never reached.
    uint4 bits = asuint(saturate(blended));
    uint4 exponent = bits >> 23u;
    uint4 shift = min(31u, 150u - exponent);
    uint4 scaled = ((bits & 0x007fffffu) | 0x00800000u) * 255u;
    uint4 midpoint = 1u << (shift - 1u);
    uint4 fraction = scaled & ((1u << shift) - 1u);
    uint4 byte = scaled >> shift;
    byte += uint4((fraction > midpoint) | ((fraction == midpoint) & ((byte & 1u) != 0u)));
    // At exponent -9 the logical shift is 32 and only zero or one is possible.
    uint4 nearZero = uint4((exponent == 118u) & (scaled > 0x80000000u));
    return float4(select(exponent >= 119u, byte, nearZero)) / 255.0;
}

#endif
