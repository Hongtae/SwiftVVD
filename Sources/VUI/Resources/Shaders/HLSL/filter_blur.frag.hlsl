//
//  File: filter_blur.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "image.hlsli"
#include "half_rounding.hlsli"
#define SRGB_TRANSPORT_BINDING 2
#include "srgb8_transport.hlsli"
#include "srgb8_sampling.hlsli"

float4 roundHalf4(float4 value)
{
    return float4(round_to_half_rte(value.r), round_to_half_rte(value.g),
                  round_to_half_rte(value.b), round_to_half_rte(value.a));
}


[[vk::binding(1, 0)]] StructuredBuffer<uint> noiseSamples;

struct Constants
{
    float4 offsets[2];
    float4 weights[2];
    float resolution[2];
    float direction[2];
    uint pairCount;
    uint outputOptions;
    float2 noiseOffset;
    float pixelSampleScale;
};

[[vk::push_constant]] ConstantBuffer<Constants> constants;

float3 halfColor(float3 color) { return f16tof32(f32tof16(color) & 0xffffu); }

float4 blurSample(float2 uv, float2 resolution)
{
    // Quantize texture samples independently of native half support.
    float4 sampled;
    [branch] if ((constants.outputOptions & 2048u) != 0)
        sampled = sampleSRGB8LinearPixel(clamp(uv, 0.5, resolution - 0.5));
    else if ((constants.outputOptions & 128u) != 0)
        sampled = sampleRGBA8LinearPixel(imageTexture, clamp(uv, 0.5, resolution - 0.5));
    else
        sampled = imageTexture.SampleLevel(imageSampler, clamp(uv, 0.5, resolution - 0.5), 0.0);
    return roundHalf4(sampled);
}

float4 filter_blur(FragmentInput input, float4 position : SV_Position) : SV_Target0
{
    float2 resolution = float2(constants.resolution[0], constants.resolution[1]);
    float2 direction = float2(constants.direction[0], constants.direction[1]);
    float2 samplePosition = constants.pixelSampleScale > 0.0
        ? position.xy * constants.pixelSampleScale : input.textureCoordinate * resolution;
    float4 color = 0.0;
    uint resampling = (constants.outputOptions >> 8) & 3;
    if (resampling == 1)
        color = blurSample(samplePosition, resolution);
    else if (resampling == 2)
    {
        float2 offset = 1.0;
        color = blurSample(samplePosition - offset, resolution) * 0.25;
        color = mad(blurSample(samplePosition + float2(-offset.x, offset.y), resolution), 0.25, color);
        color = mad(blurSample(samplePosition + float2(offset.x, -offset.y), resolution), 0.25, color);
        color = mad(blurSample(samplePosition + offset, resolution), 0.25, color);
    }
    for (uint i = 0; resampling == 0 && i < constants.pairCount; ++i)
    {
        float2 offset = constants.offsets[i / 4][i % 4] * direction;
        float weight = constants.weights[i / 4][i % 4];
        color = mad(blurSample(samplePosition - offset, resolution), weight, color);
        color = mad(blurSample(samplePosition + offset, resolution), weight, color);
    }
    // Keep the accumulated value until the attachment conversion. Half
    // rounding belongs to the color operations that consume the blur result.
    if ((constants.outputOptions & 3) != 0)
        color = float4(roundHalf4(color));
    color *= input.color;
    if ((constants.outputOptions & 1) != 0)
        color = premultipliedLinearToSrgb(color);
    if ((constants.outputOptions & 2) != 0)
        color = float4(halfColor(color.rgb / max(color.a, f16tof32(0x1d1f))), 1.0);
    if ((constants.outputOptions & 4) != 0)
    {
        float4 ditherInput = float4(roundHalf4(color));
        // Input padding preserves the receiving pass's pixel basis.
        uint2 pixel = uint2(int2(floor(position.xy + constants.noiseOffset))) & 31u;
        uint packed = noiseSamples[pixel.y * 32u + pixel.x];
        float3 noise = halfColor(float3(
            (packed >> 16) & 255u, (packed >> 8) & 255u, packed & 255u) / 255.0);
        float3 offset = halfColor(mad(
            noise, f16tof32(0x2004), f16tof32(0x9c04)));
        color.rgb = halfColor(mad(offset, ditherInput.a, ditherInput.rgb));
    }
    if ((constants.outputOptions & 4096u) != 0)
    {
        float4 narrowed = roundHalf4(color);
        return float4(srgb8Store(narrowed.rgb), narrowed.a);
    }
    if ((constants.outputOptions & 8u) != 0)
        return round(saturate(color) * 255.0) / 255.0;
    return color;
}
