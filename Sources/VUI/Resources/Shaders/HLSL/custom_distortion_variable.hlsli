//
//  File: custom_distortion_variable.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "custom_variable_argument.hlsli"

[[vk::binding(0, 0)]] Texture2D<float4> sourceTexture;
[[vk::binding(1, 0)]] SamplerState sourceSampler;

uint distortionVariableIndex(float2 position)
{
    uint count = arguments._argument0Count;
    uint offset = uint(abs(floor(position.x))) % min(count, 7u);
    return position.x < 12 ? offset : count - 1 - offset;
}

float4 distortionVariableSample(float2 position, float2 value)
{
    float count = float(arguments._argument0Count);
    float2 bias = float2(count / 1024.0 - 0.25, 0.5 - count / 2048.0);
    if (arguments._argument0Count != 0)
        position += float2(mad(value.x, 0.75, bias.x), mad(value.y, -0.5, bias.y));
    return sampleLayer(arguments._drawingContext, sourceTexture, sourceSampler, position);
}
