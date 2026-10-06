//
//  File: custom_shading_variable_float.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "custom_variable_argument.hlsli"

[[vk::binding(0, 2)]] StructuredBuffer<float> values;

float4 custom_shading_variable_float(FragmentInput input) : SV_Target0
{
    float2 position = input.shaderPosition;
    return variableOutput(float4(arguments._argument0Count == 0 ? 0 : shaderHalf(values[variableIndex(position)]), 0.25, 0.5, 0.5));
}
