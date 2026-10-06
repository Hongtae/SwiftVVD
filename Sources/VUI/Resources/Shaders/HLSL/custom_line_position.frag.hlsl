//
//  File: custom_line_position.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "custom_shader.hlsli"

struct FragmentInput
{
    [[vk::location(2)]] noperspective float2 shaderPosition : TEXCOORD1;
};

struct Arguments
{
    float4 value;
    DrawingContext _drawingContext;
};

[[vk::push_constant]] ConstantBuffer<Arguments> arguments;

float4 custom_line_position(FragmentInput input) : SV_Target0
{
    float2 position = input.shaderPosition;
    float alpha = arguments.value.a * mad(position.x, 1.0 / 128.0,
                                         mad(position.y, 1.0 / 256.0, 0.5));
    float4 paint = float4(arguments.value.r * mad(position.x, 1.0 / 32.0, 0.25),
                          arguments.value.g * mad(position.y, 1.0 / 32.0, 0.25),
                          arguments.value.b, 1.0);
    return shaderHalf(paint * alpha);
}
