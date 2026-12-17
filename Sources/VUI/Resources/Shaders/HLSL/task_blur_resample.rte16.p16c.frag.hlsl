//
//  File: task_blur_resample.rte16.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "image.hlsli"
#include "half_rounding.hlsli"
#include "srgb8_transport.hlsli"

struct Constants
{
    float sampleScale;
    uint sourceOptions;
    float2 sampleOffset;
    float2 sourceMinimum;
    float2 sourceMaximum;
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

float4 task_blur_resample(FragmentInput input, float4 position : SV_Position) : SV_Target0
{
    float2 samplePosition = mad(position.xy, constants.sampleScale, constants.sampleOffset);
    float4 color;
    [branch] if ((constants.sourceOptions & 8u) != 0)
    {
        color = regionSample(samplePosition + float2(-1.0, 1.0)) * 0.25;
        color = mad(regionSample(samplePosition + float2(1.0, 1.0)), 0.25, color);
        color = mad(regionSample(samplePosition + float2(-1.0, -1.0)), 0.25, color);
        color = mad(regionSample(samplePosition + float2(1.0, -1.0)), 0.25, color);
    }
    else
        color = regionSample(samplePosition);
    if ((constants.sourceOptions & 4u) != 0)
    {
        color = float4(round_to_half_rte(color.r), round_to_half_rte(color.g),
                       round_to_half_rte(color.b), round_to_half_rte(color.a));
        // The sRGB transfer leaves the linear alpha byte untouched.
        return float4(srgb8Store(color.rgb), round(saturate(color.a) * 255.0) / 255.0);
    }
    // Quantize the accumulation directly for normalized attachments.
    // A separate Half conversion would change low-alpha color samples.
    if ((constants.sourceOptions & 32u) != 0)
        return round(saturate(color) * 255.0) / 255.0;
    return color;
}
