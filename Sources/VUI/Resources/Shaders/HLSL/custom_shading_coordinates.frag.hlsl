//
//  File: custom_shading_coordinates.frag.hlsl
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
    float4 bounds;
    float4 _color_tint;
    float mode;
    DrawingContext _drawingContext;
};

[[vk::push_constant]] ConstantBuffer<Arguments> arguments;

float4 custom_shading_coordinates(FragmentInput input) : SV_Target0
{
    float2 position = input.shaderPosition;
    float2 factor = shaderHalf(0.125 + clamp(position / 32.0, 0.0, 1.0) * 0.5);
    if (arguments.mode != 0)
    {
        factor = shaderHalf(0.125 + clamp((arguments.bounds.xy + arguments.bounds.zw) / 32.0, 0.0, 1.0) * 0.5);
    }
    return float4(shaderHalf(factor.x * 0.75), shaderHalf(factor.y * 0.75),
                  shaderHalf(shaderHalf(arguments._color_tint.r) * 0.75), 0.75);
}
