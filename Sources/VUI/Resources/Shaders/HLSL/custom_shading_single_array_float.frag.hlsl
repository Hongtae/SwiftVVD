//
//  File: custom_shading_single_array_float.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "custom_shader.hlsli"

struct FragmentInput
{
    [[vk::location(0)]] float2 textureCoordinate : TEXCOORD0;
};

struct Arguments
{
    float values[1];
    DrawingContext _drawingContext;
};

[[vk::push_constant]] ConstantBuffer<Arguments> arguments;

float4 custom_shading_single_array_float(FragmentInput input) : SV_Target0
{
    float4 tint = float4(shaderHalf(arguments.values[0]), 0.25, 0.5, 0.5);
    float4 output = shaderHalf(float4(0.125 + tint.rgb * 0.25, 0.25 + tint.a * 0.5));
    output.r = shaderHalf(output.r + 1.0 / 512.0);
    return output;
}
