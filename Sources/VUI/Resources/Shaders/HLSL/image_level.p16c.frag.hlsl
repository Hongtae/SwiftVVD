//
//  File: image_level.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "image.hlsli"

struct Constants
{
    float2 scale;
    float2 offset;
    float2 minimum;
    float2 maximum;
    uint levels;
};

[[vk::push_constant]] ConstantBuffer<Constants> constants;

float4 levelSample(float2 position)
{
    float2 bounded = clamp(position, constants.minimum, constants.maximum);
    // The receiver admits four-channel 8-bit UNorm sources. Filtering decoded
    // texels preserves the sample's precision before its Half conversion.
    return f16tof32(f32tof16(sampleRGBA8LinearPixel(imageTexture, bounded)));
}

float4 image_level(FragmentInput input, float4 position : SV_Position) : SV_Target0
{
    float2 coordinate = mad(position.xy, constants.scale, constants.offset);
    if (constants.levels == 1) return levelSample(coordinate);
    float4 color = levelSample(coordinate + float2(-1.0, 1.0)) * 0.25;
    color = mad(levelSample(coordinate + float2(1.0, 1.0)), 0.25, color);
    color = mad(levelSample(coordinate + float2(-1.0, -1.0)), 0.25, color);
    color = mad(levelSample(coordinate + float2(1.0, -1.0)), 0.25, color);
    return f16tof32(f32tof16(color));
}
