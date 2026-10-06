//
//  File: custom_distortion_variable_float.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "custom_distortion_variable.hlsli"

[[vk::binding(0, 2)]] StructuredBuffer<float> values;

float4 custom_distortion_variable_float(FragmentInput input) : SV_Target0
{
    float2 position = input.shaderPosition;
    float value = 0;
    if (arguments._argument0Count != 0)
        value = values[distortionVariableIndex(position)];
    return distortionVariableSample(position, float2(value, 0.25));
}
