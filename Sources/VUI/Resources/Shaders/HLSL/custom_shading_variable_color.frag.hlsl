//
//  File: custom_shading_variable_color.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "custom_variable_argument.hlsli"

[[vk::binding(0, 2)]] StructuredBuffer<float4> _color_values;

float4 custom_shading_variable_color(FragmentInput input) : SV_Target0
{
    float2 position = input.shaderPosition;
    return variableOutput(arguments._argument0Count == 0 ? float4(0, 0, 0, 0) : _color_values[variableIndex(position)]);
}
