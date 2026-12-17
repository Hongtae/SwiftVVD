//
//  File: image_quadratic.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef IMAGE_QUADRATIC_HLSLI
#define IMAGE_QUADRATIC_HLSLI

#include "half_rounding.hlsli"
#include "half_fma.hlsli"
#include "image_filtering.hlsli"

float2 roundQuadraticHalf(float2 value)
{
    return float2(round_to_half_rte(value.x), round_to_half_rte(value.y));
}

float4 roundQuadraticHalf(float4 value)
{
    return float4(round_to_half_rte(value.x), round_to_half_rte(value.y),
                  round_to_half_rte(value.z), round_to_half_rte(value.w));
}

float4 fusedQuadraticHalf(float weight, float4 a, float4 b)
{
    weight = round_to_half_rte(weight);
    return float4(roundFusedHalfMultiplyAdd(weight, a.x, b.x),
                  roundFusedHalfMultiplyAdd(weight, a.y, b.y),
                  roundFusedHalfMultiplyAdd(weight, a.z, b.z),
                  roundFusedHalfMultiplyAdd(weight, a.w, b.w));
}

float4 sampleQuadraticImage(float2 pixel, float2 size, bool normalizedSampler, bool explicitFiltering)
{
    [branch] if (explicitFiltering)
        return sampleRGBA8LinearPixel(imageTexture, pixel);
    return imageTexture.SampleLevel(imageSampler, normalizedSampler ? pixel / size : pixel, 0);
}

half4 combineQuadraticSamples(float2 first, float2 second, half2 weight, float2 size,
                              bool normalizedSampler, bool explicitFiltering)
{
    half4 a = half4(sampleQuadraticImage(first, size, normalizedSampler, explicitFiltering));
    half4 b = half4(sampleQuadraticImage(float2(second.x, first.y), size, normalizedSampler, explicitFiltering));
    half4 c = half4(sampleQuadraticImage(float2(first.x, second.y), size, normalizedSampler, explicitFiltering));
    half4 d = half4(sampleQuadraticImage(second, size, normalizedSampler, explicitFiltering));
    // Round the six fused operations directly to binary16.
    half4 upper = half4(fusedQuadraticHalf(
        float(weight.x), roundQuadraticHalf(float4(a)),
        fusedQuadraticHalf(float(weight.x), -roundQuadraticHalf(float4(b)),
                           roundQuadraticHalf(float4(b)))));
    half4 lower = half4(fusedQuadraticHalf(
        float(weight.x), roundQuadraticHalf(float4(c)),
        fusedQuadraticHalf(float(weight.x), -roundQuadraticHalf(float4(d)),
                           roundQuadraticHalf(float4(d)))));
    half4 sample = half4(fusedQuadraticHalf(
        float(weight.y), roundQuadraticHalf(float4(upper)),
        fusedQuadraticHalf(float(weight.y), -roundQuadraticHalf(float4(lower)),
                           roundQuadraticHalf(float4(lower)))));
    return sample;
}

half4 reconstructQuadraticImage(float2 coordinate, float2 size, float4 bounds,
                                bool normalizedSampler, bool explicitFiltering)
{
    float2 pixel = coordinate * size;
    float2 base = floor(pixel);
    half2 fraction = half2(pixel - base);
    half2 square = fraction * fraction;
    half2 numerator = (fraction - square) + half(0.5);
    half2 weight = mad(square, half(-0.5), half(1.0));
    float2 first = clamp(base - 0.5 + float2(numerator / weight),
                         bounds.xy, bounds.zw);
    float2 second = clamp(base + 1.5,
                          bounds.xy, bounds.zw);
    return combineQuadraticSamples(first, second, weight, size, normalizedSampler, explicitFiltering);
}

half4 reconstructQuadraticPixels(float2 coordinate, float2 size, float4 bounds,
                                bool explicitFiltering)
{
    float2 pixel = coordinate * size;
    float2 base = floor(pixel);
    // The pixel sampler uses rounded Half terms and a Float offset.
    // Reassociation or a Half quotient can cross a bilinear weight step.
    precise float2 fraction = roundQuadraticHalf(pixel - base);
    precise float2 square = roundQuadraticHalf(fraction * fraction);
    precise float2 numerator = roundQuadraticHalf(roundQuadraticHalf(fraction + 0.5) - square);
    half2 weight = half2(roundQuadraticHalf(1.0 - square * 0.5));
    precise float2 first = clamp(base - 0.5 + numerator / float2(weight),
                                 bounds.xy, bounds.zw);
    float2 second = clamp(base + 1.5,
                          bounds.xy, bounds.zw);
    return combineQuadraticSamples(first, second, weight, size, false, explicitFiltering);
}

#endif
