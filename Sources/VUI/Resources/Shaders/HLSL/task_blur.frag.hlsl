//
//  File: task_blur.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "image.hlsli"

struct Constants
{
    float4 offsets[2];
    float4 weights[2];
    float2 sampleOffset;
    float2 sourceMinimum;
    float2 sourceMaximum;
    float2 direction;
    uint pairCount;
};

[[vk::push_constant]] ConstantBuffer<Constants> constants;

float4 regionSample(float2 position)
{
    float2 bounded = clamp(position, constants.sourceMinimum, constants.sourceMaximum);
    return f16tof32(f32tof16(imageTexture.SampleLevel(imageSampler, bounded, 0.0)));
}

float4 task_blur(FragmentInput input, float4 position : SV_Position) : SV_Target0
{
    float2 samplePosition = position.xy + constants.sampleOffset;
    float4 color = 0.0;
    for (uint i = 0; i < constants.pairCount; ++i)
    {
        float2 offset = constants.offsets[i / 4][i % 4] * constants.direction;
        float weight = constants.weights[i / 4][i % 4];
        color = mad(regionSample(samplePosition - offset), weight, color);
        color = mad(regionSample(samplePosition + offset), weight, color);
    }
    return f16tof32(f32tof16(color));
}
