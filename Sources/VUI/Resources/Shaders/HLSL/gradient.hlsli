//
//  File: gradient.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "color_transfer.hlsli"
#include "half_rounding.hlsli"

struct FragmentInput
{
    float4 position : SV_Position;
#ifdef PRIMITIVE_GRADIENT
    [[vk::location(0)]] noperspective float2 textureCoordinate : TEXCOORD0;
    [[vk::location(1)]] noperspective float2 primitivePosition : TEXCOORD1;
#else
    [[vk::location(0)]] float2 textureCoordinate : TEXCOORD0;
    [[vk::location(1)]] float4 color : COLOR0;
#endif
};

struct Stop { float4 color; float4 coefficients; };

[[vk::binding(0, 0)]] StructuredBuffer<Stop> stops;
[[vk::binding(1, 0)]] StructuredBuffer<uint> noiseSamples;

struct Constants {
    uint count; uint colorSpace; uint options; uint opaque;
#ifdef RADIAL2_GRADIENT
    float4 geometry;
#elif defined(CONIC_GRADIENT)
    float2 geometry;
    float2 framebufferCenter;
#elif defined(CURVED_GRADIENT)
    float2 geometry;
#endif
#ifdef PRIMITIVE_GRADIENT
    [[vk::offset(32)]] float2 edges;
    float cornerRadius0;
    float cornerRadius1;
    float cornerRadius2;
    float cornerRadius3;
    float distanceScale;
    uint kind;
    uint mode;
    float strokeRadius;
    float alpha;
    float axisCenterX;
    float axisCenterY;
    float axisScaleU;
    float axisScaleV;
    uint axisSwapped;
#endif
};

[[vk::push_constant]] ConstantBuffer<Constants> constants;

#ifdef CONIC_GRADIENT
float2 conicCoordinate(FragmentInput input)
{
    const uint framebufferCoordinates = 1u << 31;
    return (constants.options & framebufferCoordinates) != 0
        ? input.position.xy - constants.framebufferCenter
        : input.textureCoordinate;
}
#endif

#ifdef PRIMITIVE_GRADIENT
float gradientCoverageHalf(float value) { return f16tof32(f32tof16(value) & 0xffffu); }

#include "primitive_distance.hlsli"

float primitiveGradientCoverage(FragmentInput input)
{
    if (constants.kind == 1) return constants.alpha;
    if (constants.kind == 11)
    {
        float2 footprint = fwidth(input.primitivePosition);
        float2 lower = max(mad(-footprint, 0.5, input.primitivePosition), -constants.edges);
        float2 upper = min(mad(footprint, 0.5, input.primitivePosition), constants.edges);
        float2 overlap = max(upper - lower, 0.0);
        float area = saturate((overlap.x * overlap.y) / (footprint.x * footprint.y));
        return gradientCoverageHalf(gradientCoverageHalf(area) * constants.alpha);
    }
    float2 position = input.primitivePosition;
    if (constants.axisScaleU != 0.0)
    {
        float2 delta = input.position.xy - float2(constants.axisCenterX, constants.axisCenterY);
        position = (constants.axisSwapped ? delta.yx : delta) * float2(constants.axisScaleU, constants.axisScaleV);
    }
    float d = primitiveDistance(constants.kind, position, constants.edges,
        float4(constants.cornerRadius0, constants.cornerRadius1,
               constants.cornerRadius2, constants.cornerRadius3));
    float footprint = fwidth(d);
    if (constants.mode == 1 && constants.kind == 3)
    {
        // The hard capsule compares Float32 distance with a Half threshold.
        // Keep both conversions observable when the compiler combines them.
        float threshold = round_to_half_rte(round_to_half_rte(footprint) * 0.5);
        return d < threshold ? constants.alpha : 0.0;
    }
    float threshold = gradientCoverageHalf(gradientCoverageHalf(footprint) * 0.5);
    if (constants.mode == 1) return d < threshold ? constants.alpha : 0.0;
    float t = saturate(gradientCoverageHalf(
        gradientCoverageHalf(threshold - gradientCoverageHalf(d)) /
        gradientCoverageHalf(threshold + threshold)));
    float coverage = gradientCoverageHalf(gradientCoverageHalf(t * t) *
        gradientCoverageHalf(mad(t, -2.0, 3.0)));
    return gradientCoverageHalf(coverage * constants.alpha);
}
#ifndef PRIMITIVE_GRADIENT_OUTPUT_TYPE
#define PRIMITIVE_GRADIENT_OUTPUT_TYPE float4
#endif
#endif

// Gradient interpolation rounds each intermediate to binary16 nearest-even.
// Implicit packing can instead round toward zero and change the later
// perceptual conversion, especially where its color terms cancel.
float halfColor(float value) { return round_to_half_rte(value); }
float3 halfColor(float3 value)
{
    return float3(halfColor(value.x), halfColor(value.y), halfColor(value.z));
}
float4 halfColor(float4 value)
{
    return float4(halfColor(value.xyz), halfColor(value.w));
}

float halfFraction(float value)
{
    const float upper = f16tof32(0x3bff);
    // The fractional interval excludes one, including nonfinite inputs.
    // Keep the bit test observable under shader fast-math compilation.
    if ((asuint(value) & 0x7fffffffu) >= 0x7f800000u) return upper;
    return min(halfColor(value - floor(value)), upper);
}

float4 ditherGradient(float4 color, FragmentInput input)
{
    uint2 pixel = uint2(input.position.xy) & 31u;
    uint packed = noiseSamples[pixel.y * 32u + pixel.x];
    float3 noise = halfColor(float3(
        (packed >> 16) & 255u, (packed >> 8) & 255u, packed & 255u) / 255.0);
    float3 offset = halfColor(mad(
        noise, f16tof32(0x2004), f16tof32(0x9c04)));
    float3 dithered = mad(offset, color.a, color.rgb);
    color.rgb = float3(round_to_half_rte(dithered.r), round_to_half_rte(dithered.g),
                       round_to_half_rte(dithered.b));
    return color;
}

float4 sampleGradient(float value)
{
    float t = halfColor(value);
    #ifndef CONIC_GRADIENT
    if ((constants.options & 2) != 0)
    {
        t = halfColor(halfFraction(halfColor(t * 0.5)) * 2.0);
        if (t > 1.0) t = halfColor(2.0 - t);
    }
    else if ((constants.options & 1) != 0)
        t = halfFraction(t);
    else
        t = saturate(t);
    #endif
    uint index = 0;
    float fraction = saturate(halfColor(mad(t, stops[0].coefficients.x, stops[0].coefficients.y)));
    // Test for another interval at the loop header. Lanes that have found
    // their interval retain the last fraction when the loop finishes.
    while (index + 2 < constants.count && !(fraction < 1.0))
    {
        ++index;
        fraction = saturate(halfColor(mad(t, stops[index].coefficients.x, stops[index].coefficients.y)));
    }
    float4 lower = stops[0].coefficients.z != 0
        ? halfColor(mad(-stops[index].color, fraction, stops[index].color))
        : halfColor(stops[index].color * halfColor(1.0 - fraction));
    float4 color = halfColor(mad(stops[index + 1].color, fraction, lower));
    if (constants.colorSpace == 0) return color;
    if (constants.opaque == 0)
    {
        if (!(color.a > f16tof32(0x1419))) return 0.0;
        color.rgb = halfColor(color.rgb / color.a);
    }
    if (constants.colorSpace == 2)
    {
        float3 cubed = halfColor(color.rgb * halfColor(color.rgb * color.rgb));
        float3 result = halfColor(cubed.y * f16tof32(uint3(0xc29e, 0x4138, 0xb9a1)));
        result = halfColor(mad(cubed.x, f16tof32(uint3(0x4414, 0xbd13, 0x9c4c)), result));
        color.rgb = halfColor(mad(cubed.z, f16tof32(uint3(0x3364, 0xb576, 0x3ed5)), result));
    }
    // Evaluate the midpoint of each half-color transfer-table bin. Zero and
    // unit bins have exact endpoints, independently of the midpoint value.
    uint3 bins = f32tof16(abs(color.rgb)) >> 3;
    float3 midpoint = f16tof32((bins << 3) | 4);
    float3 encoded = halfColor(linearToSrgb(midpoint));
    encoded = float3(bins.x == 0 ? 0 : bins.x == 1920 ? 1 : encoded.x,
                     bins.y == 0 ? 0 : bins.y == 1920 ? 1 : encoded.y,
                     bins.z == 0 ? 0 : bins.z == 1920 ? 1 : encoded.z);
    color.rgb = sign(color.rgb) * encoded;
    if (constants.opaque == 0) color.rgb = halfColor(color.rgb * color.a);
    return color;
}
