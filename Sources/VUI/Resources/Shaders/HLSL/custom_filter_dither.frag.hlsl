//
//  File: custom_filter_dither.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "custom_shader.hlsli"

struct Arguments { float4 value; };
[[vk::push_constant]] ConstantBuffer<Arguments> arguments;

float4 custom_filter_dither() : SV_Target0
{
    return shaderHalf(arguments.value);
}
