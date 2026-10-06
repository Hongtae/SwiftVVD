//
//  File: custom_filter.hlsli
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
    float2 offset;
    float gain;
    float4 _color_tint;
    DrawingContext _drawingContext;
};

[[vk::push_constant]] ConstantBuffer<Arguments> arguments;
[[vk::binding(0, 0)]] Texture2D<float4> sourceTexture;
[[vk::binding(1, 0)]] SamplerState sourceSampler;

float4 custom_filter(FragmentInput input) : SV_Target0
{
    float2 position = input.shaderPosition;
#if FILTER_MODE == 1
#if POSITION_VARIANT
    position += arguments.offset * clamp(0.25 + position.yx / 48.0, 0.25, 1.0);
#else
    position += arguments.offset;
#endif
    return sampleLayer(arguments._drawingContext, sourceTexture, sourceSampler, position);
#else
#if FILTER_MODE == 2
    float4 color = sampleLayer(arguments._drawingContext, sourceTexture, sourceSampler,
                               position + arguments.offset);
#if POSITION_VARIANT
    float4 second = sampleLayer(arguments._drawingContext, sourceTexture, sourceSampler,
                                position - arguments.offset * 0.5);
    float weight = shaderHalf(clamp(0.25 + position.x / 48.0, 0.25, 0.75));
    return shaderHalf(shaderHalf(color * weight) + shaderHalf(second * shaderHalf(1.0 - weight)));
#endif
#else
    float4 color = shaderHalf(sourceTexture.Sample(sourceSampler, input.textureCoordinate));
#endif
#if POSITION_VARIANT
    float2 factor = shaderHalf(0.25 + clamp(position / 32.0, 0.0, 1.0) * 0.5);
    return float4(shaderHalf(color.r * factor.x), shaderHalf(color.g * factor.y),
                  shaderHalf(color.b * shaderHalf(arguments.gain)), shaderHalf(color.a * 0.875));
#else
    float red = shaderHalf(shaderHalf(color.b * shaderHalf(arguments.gain)) +
                           shaderHalf(shaderHalf(shaderHalf(arguments._color_tint.r) * color.a) * 0.125));
    return float4(red, color.r, shaderHalf(color.g * 0.5), shaderHalf(color.a * 0.875));
#endif
#endif
}
