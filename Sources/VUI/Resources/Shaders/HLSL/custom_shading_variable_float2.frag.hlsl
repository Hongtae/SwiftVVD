//
//  File: custom_shading_variable_float2.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "custom_variable_argument.hlsli"

[[vk::binding(0, 2)]] StructuredBuffer<float2> values;

float4 custom_shading_variable_float2(FragmentInput input) : SV_Target0
{
    float2 position = input.shaderPosition;
    float4 tint = arguments._argument0Count == 0 ? float4(0, 0, 0.5, 0.5) : shaderHalf(float4(values[variableIndex(position)], 0.5, 0.5));
    return variableOutput(tint);
}
