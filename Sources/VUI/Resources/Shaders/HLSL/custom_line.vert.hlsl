//
//  File: custom_line.vert.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

struct VertexInput
{
    [[vk::location(0)]] float2 position : POSITION0;
    [[vk::location(1)]] float2 textureCoordinate : TEXCOORD0;
    [[vk::location(2)]] float4 coordinates : COLOR0;
};

struct VertexOutput
{
    float4 position : SV_Position;
    [[vk::location(0)]] float2 textureCoordinate : TEXCOORD0;
    [[vk::location(1)]] float4 color : COLOR0;
    [[vk::location(2)]] noperspective float2 shaderPosition : TEXCOORD1;
    [[vk::location(3)]] noperspective float2 primitivePosition : TEXCOORD2;
};

VertexOutput custom_line(VertexInput input)
{
    VertexOutput output;
    output.position = float4(input.position, 0, 1);
    output.textureCoordinate = input.textureCoordinate;
    output.color = float4(1, 1, 1, 1);
    output.shaderPosition = input.coordinates.zw;
    output.primitivePosition = input.coordinates.xy;
    return output;
}
