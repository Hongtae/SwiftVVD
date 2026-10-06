//
//  File: custom_shading_color_array.frag.hlsl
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
    float4 colors[2];
    DrawingContext _drawingContext;
};

[[vk::push_constant]] ConstantBuffer<Arguments> arguments;

float4 custom_shading_color_array(FragmentInput input) : SV_Target0
{
    float2 position = input.shaderPosition;
    float4 tint = arguments.colors[position.x < 12 ? 0 : 1];
    return shaderHalf(float4(0.125 + tint.rgb * 0.5, 0.25 + tint.a * 0.5));
}
