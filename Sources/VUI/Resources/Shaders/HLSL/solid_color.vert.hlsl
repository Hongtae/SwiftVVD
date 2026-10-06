//
//  File: solid_color.vert.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

struct VertexInput
{
    [[vk::location(0)]] float2 position : POSITION0;
    [[vk::location(2)]] float4 color : COLOR0;
};

struct VertexOutput
{
    float4 position : SV_Position;
    [[vk::location(1)]] nointerpolation float4 color : COLOR0;
};

VertexOutput solid_color(VertexInput input)
{
    VertexOutput output;
    output.position = float4(input.position, 0.0, 1.0);
    // A constant paint must retain nonfinite values through rasterization.
    output.color = input.color;
    return output;
}
