//
//  File: gradient_color.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef GRADIENT_COLOR_HLSLI
#define GRADIENT_COLOR_HLSLI

#include "half_rounding.hlsli"

[[vk::binding(0, 1)]] ByteAddressBuffer transferTables;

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

float3 perceptualToLinear(float3 color)
{
    float3 cubed = halfColor(color * halfColor(color * color));
    // The first term is rounded before the fused addition. Primitive
    // and general paint have different product orders. This matters
    // near primary colors where the two terms nearly cancel.
#ifdef PRIMITIVE_GRADIENT
    float3 result = halfColor(cubed.yxy * f16tof32(uint3(0xc29e, 0xbd13, 0xb9a1)));
    result = halfColor(mad(cubed.xyx, f16tof32(uint3(0x4414, 0x4138, 0x9c4c)), result));
#else
    float3 result = halfColor(cubed.x * f16tof32(uint3(0x4414, 0xbd13, 0x9c4c)));
    result = halfColor(mad(cubed.y, f16tof32(uint3(0xc29e, 0x4138, 0xb9a1)), result));
#endif
    return halfColor(mad(cubed.z, f16tof32(uint3(0x3364, 0xb576, 0x3ed5)), result));
}

float4 gradientOutput(float4 color, uint packed, bool transfer, bool opaque, bool perceptual)
{
    float3 noise = halfColor(float3(
        (packed >> 16) & 255u, (packed >> 8) & 255u, packed & 255u) / 255.0);
    float3 offset = halfColor(mad(noise, f16tof32(0x2004), f16tof32(0x9c04)));
    // Device-space stops are already premultiplied.
    if (!transfer) return float4(halfColor(mad(offset, color.a, color.rgb)), color.a);

    if (!opaque)
    {
        if (!(color.a > f16tof32(0x1419))) return 0.0;
        color.rgb = halfColor(color.rgb / color.a);
    }
    if (perceptual) color.rgb = perceptualToLinear(color.rgb);
    // Index the same Half transfer curve used by images and color filters.
    // Magnitudes share a bin across signs. Each word holds two adjacent bins.
    uint3 bits = f32tof16(color.rgb);
    uint3 bin = (bits & 0x7fffu) >> 3;
    uint3 packedBins = uint3(transferTables.Load((bin.x & ~1u) * 2u),
                             transferTables.Load((bin.y & ~1u) * 2u),
                             transferTables.Load((bin.z & ~1u) * 2u));
    uint3 converted = (packedBins >> ((bin & 1u) * 16u)) & 0x7fffu;
    color.rgb = f16tof32(converted | (bits & 0x8000u));
#ifdef PRIMITIVE_GRADIENT
    // Primitive paint rounds the dithered straight color before associating
    // alpha. General paint applies the scaled offset to premultiplied color.
    color.rgb = halfColor(color.rgb + offset);
    if (!opaque) color.rgb = halfColor(color.rgb * color.a);
#else
    if (!opaque) color.rgb = halfColor(color.rgb * color.a);
    color.rgb = halfColor(mad(offset, color.a, color.rgb));
#endif
    return color;
}

#endif
