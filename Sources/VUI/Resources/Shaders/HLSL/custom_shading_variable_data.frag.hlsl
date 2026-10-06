//
//  File: custom_shading_variable_data.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "custom_variable_argument.hlsli"

[[vk::binding(0, 2)]] ByteAddressBuffer values;

float4 custom_shading_variable_data(FragmentInput input) : SV_Target0
{
    float2 position = input.shaderPosition;
    float value = 0;
    if (arguments._argument0Count != 0)
    {
        uint index = variableIndex(position);
        uint byte = (values.Load(index & ~3u) >> ((index & 3u) * 8u)) & 255u;
        value = shaderHalf(float(byte) / 255.0);
    }
    return variableOutput(float4(value, 0.25, 0.5, 0.5));
}
