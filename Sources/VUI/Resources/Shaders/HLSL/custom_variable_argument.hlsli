//
//  File: custom_variable_argument.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "custom_shader.hlsli"

struct FragmentInput
{
    [[vk::location(0)]] float2 textureCoordinate : TEXCOORD0;
    [[vk::location(2)]] noperspective float2 shaderPosition : TEXCOORD1;
};

struct Arguments
{
    uint _argument0Count;
    DrawingContext _drawingContext;
};

[[vk::push_constant]] ConstantBuffer<Arguments> arguments;

uint variableIndex(float2 position)
{
    uint count = arguments._argument0Count;
    uint offset = uint(position.x) % min(count, 7u);
    return position.x < 12 ? offset : count - 1 - offset;
}

float4 variableOutput(float4 tint)
{
    float4 output = shaderHalf(float4(0.125 + tint.rgb * 0.25, 0.25 + tint.a * 0.5));
    output.r = shaderHalf(output.r + shaderHalf(float(arguments._argument0Count) / 512.0));
    return output;
}
