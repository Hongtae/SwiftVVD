//
//  File: custom_distortion_variable_color.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "custom_distortion_variable.hlsli"

[[vk::binding(0, 2)]] StructuredBuffer<float4> _color_values;

float4 custom_distortion_variable_color(FragmentInput input) : SV_Target0
{
    float2 position = input.shaderPosition;
    float2 value = float2(0, 0);
    if (arguments._argument0Count != 0)
        value = _color_values[distortionVariableIndex(position)].rg;
    return distortionVariableSample(position, value);
}
