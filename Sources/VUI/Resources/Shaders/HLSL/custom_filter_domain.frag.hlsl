//
//  File: custom_filter_domain.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "custom_shader.hlsli"

struct Arguments
{
    float2 offset;
    float gain;
    float4 _color_tint;
};

[[vk::push_constant]] ConstantBuffer<Arguments> arguments;

float4 custom_filter_domain() : SV_Target0
{
    return float4(0.25, 0.125, 0.5, shaderHalf(arguments.gain));
}
