//
//  File: custom_shading_color_arguments.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "custom_shader.hlsli"

struct Arguments
{
    float4 _color_tint;
    DrawingContext _drawingContext;
};

[[vk::push_constant]] ConstantBuffer<Arguments> arguments;

float4 custom_shading_color_arguments() : SV_Target0
{
    return shaderHalf(float4(0.125 + arguments._color_tint.rgb * 0.5,
                             0.25 + arguments._color_tint.a * 0.5));
}
