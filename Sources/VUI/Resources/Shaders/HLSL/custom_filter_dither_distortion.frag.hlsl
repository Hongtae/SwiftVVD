//
//  File: custom_filter_dither_distortion.frag.hlsl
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

[[vk::combinedImageSampler]]
[[vk::binding(0, 0)]] Texture2D<float4> imageTexture;
[[vk::combinedImageSampler]]
[[vk::binding(0, 0)]] SamplerState imageSampler;

struct Arguments
{
    DrawingContext _drawingContext;
    float4 value;
};
[[vk::push_constant]] ConstantBuffer<Arguments> arguments;

float4 custom_filter_dither_distortion(FragmentInput input) : SV_Target0
{
    float2 position = input.shaderPosition;
    position += float2(arguments.value.x - arguments.value.y,
                       arguments.value.x - arguments.value.z);
    return sampleLayer(arguments._drawingContext, imageTexture, imageSampler, position);
}
