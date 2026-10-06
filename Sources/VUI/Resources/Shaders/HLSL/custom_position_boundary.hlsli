//
//  File: custom_position_boundary.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "custom_shader.hlsli"

struct FragmentInput
{
    [[vk::location(0)]] float2 textureCoordinate : TEXCOORD0;
    [[vk::location(1)]] float4 color : COLOR0;
    [[vk::location(2)]] noperspective float2 shaderPosition : TEXCOORD1;
};

struct Arguments
{
    DrawingContext _drawingContext;
};

[[vk::push_constant]] ConstantBuffer<Arguments> arguments;
#if POSITION_BOUNDARY_MODE != 0
[[vk::binding(0, 0)]] Texture2D<float4> sourceTexture;
[[vk::binding(1, 0)]] SamplerState sourceSampler;
#endif

float4 POSITION_BOUNDARY_ENTRY(FragmentInput input) : SV_Target0
{
    float2 position = input.shaderPosition;
    uint2 cell = uint2(abs(floor(position))) % 4u;
#if POSITION_BOUNDARY_MODE == 0
    return float4(float(cell.x + 1u) / 8.0, float(cell.y + 1u) / 8.0,
                  float((cell.x + cell.y) % 4u + 1u) / 8.0, 0.75);
#elif POSITION_BOUNDARY_MODE == 1
    float4 color = shaderHalf(sourceTexture.Sample(sourceSampler, input.textureCoordinate));
    return shaderHalf(float4(color.rgb * float3(float(cell.x + 1u) / 4.0,
                                               float(cell.y + 1u) / 4.0, 0.5), color.a));
#else
    position += float2(cell.x % 2u ? 0.5 : -0.5, cell.y % 2u ? 0.25 : -0.25);
    return sampleLayer(arguments._drawingContext, sourceTexture, sourceSampler, position);
#endif
}
