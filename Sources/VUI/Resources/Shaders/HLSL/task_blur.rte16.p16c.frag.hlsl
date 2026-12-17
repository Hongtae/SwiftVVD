//
//  File: task_blur.rte16.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "image.hlsli"
#include "half_rounding.hlsli"
#include "srgb8_transport.hlsli"

struct Constants
{
    float4 offsets[2];
    float4 weights[2];
    float2 sampleOffset;
    float2 sourceMinimum;
    float2 sourceMaximum;
    float2 direction;
    uint pairCount;
    uint sourceOptions;
};

[[vk::push_constant]] ConstantBuffer<Constants> constants;

#include "srgb8_sampling.hlsli"

float4 regionSample(float2 position)
{
    float2 bounded = clamp(position, constants.sourceMinimum, constants.sourceMaximum);
    float4 sampled;
    [branch] if ((constants.sourceOptions & 1u) != 0)
        sampled = sampleRGBA8LinearPixel(imageTexture, bounded);
    else if ((constants.sourceOptions & 2u) != 0)
        sampled = sampleSRGB8LinearPixel(bounded);
    else
        sampled = imageTexture.SampleLevel(imageSampler, bounded, 0.0);
    return float4(round_to_half_rte(sampled.r), round_to_half_rte(sampled.g),
                  round_to_half_rte(sampled.b), round_to_half_rte(sampled.a));
}

float4 task_blur(FragmentInput input, float4 position : SV_Position) : SV_Target0
{
    // An opaque alpha-only destination receives the normalized alpha lane.
    // That lane is one independently of the source color or sample alpha.
    if ((constants.sourceOptions & 24u) == 24u) return 1.0;
    float2 samplePosition = position.xy + constants.sampleOffset;
    float4 color = 0.0;
    for (uint i = 0; i < constants.pairCount; ++i)
    {
        float2 offset = constants.offsets[i / 4][i % 4] * constants.direction;
        float weight = constants.weights[i / 4][i % 4];
        color = mad(regionSample(samplePosition - offset), weight, color);
        color = mad(regionSample(samplePosition + offset), weight, color);
    }
    if ((constants.sourceOptions & 8u) != 0)
    {
        half4 narrowed = half4(color);
        half denominator = max(narrowed.a, half(f16tof32(0x1d1f)));
        half3 normalized = narrowed.rgb / denominator;
        color = float4(normalized, 1.0);
    }
    if ((constants.sourceOptions & 4u) != 0)
    {
        // The attachment consumes the accumulation directly. A separate Half
        // rounding here changes the following UNORM12 storage bucket.
        // The sRGB transfer leaves the linear alpha byte untouched.
        return float4(srgb8Store(color.rgb), round(saturate(color.a) * 255.0) / 255.0);
    }
    if ((constants.sourceOptions & 32u) != 0)
        return round(saturate(color) * 255.0) / 255.0;
    // Other targets retain their existing attachment conversion without an
    // additional Half narrowing before the final store.
    return color;
}
