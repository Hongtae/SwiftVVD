//
//  File: custom_mixed_resources.hlsli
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
    float4 _color_tint;
    float gain;
#if MIXED_ORDER == 0
    uint _argument1Count;
    uint _argument2Count;
#else
    uint _argument0Count;
    uint _argument2Count;
#endif
    DrawingContext _drawingContext;
};
[[vk::push_constant]] ConstantBuffer<Arguments> arguments;

#if MIXED_ORDER == 0
[[vk::binding(1, 2)]] ByteAddressBuffer bytes;
[[vk::binding(2, 2)]] StructuredBuffer<float> values;
#define BYTE_COUNT arguments._argument1Count
#define FLOAT_COUNT arguments._argument2Count
#else
[[vk::binding(2, 2)]] ByteAddressBuffer bytes;
[[vk::binding(0, 2)]] StructuredBuffer<float> values;
#define BYTE_COUNT arguments._argument2Count
#define FLOAT_COUNT arguments._argument0Count
#endif

#if MIXED_MODE == 0
[[vk::binding(0, 0)]] Texture2D<float4> imageTexture;
#else
[[vk::binding(1, 0)]] Texture2D<float4> imageTexture;
[[vk::combinedImageSampler]] [[vk::binding(0, 0)]] Texture2D<float4> sourceTexture;
[[vk::combinedImageSampler]] [[vk::binding(0, 0)]] SamplerState sourceSampler;
#endif

uint mixedIndex(float2 position, uint count)
{
    if (count == 0) return 0;
    uint offset = uint(abs(position.x)) % min(count, 7);
    return position.x < 12 ? offset : count - 1 - offset;
}

float4 mixedPacket(float2 position)
{
    uint width, height;
    imageTexture.GetDimensions(width, height);
    int2 texel = int2(floor(position / 24.0 * float2(width, height)));
    texel = clamp(texel, int2(0, 0), int2(width - 1, height - 1));
    float4 pixel = shaderHalf(imageTexture.Load(int3(texel, 0)));
    float scalar = FLOAT_COUNT == 0 ? 0.125 : shaderHalf(values[mixedIndex(position, FLOAT_COUNT)]);
    uint byteIndex = mixedIndex(position, BYTE_COUNT);
    uint byte = BYTE_COUNT == 0 ? 0 : (bytes.Load((byteIndex / 4) * 4) >> ((byteIndex % 4) * 8)) & 255;
    float value = BYTE_COUNT == 0 ? 0.0625 : shaderHalf(float(byte) / 255.0);
    float4 output = shaderHalf(shaderHalf(0.0625 + shaderHalf(pixel * 0.25)) +
                               shaderHalf(shaderHalf(arguments._color_tint) * 0.125));
    output.r = shaderHalf(output.r + shaderHalf(scalar * 0.125));
    output.g = shaderHalf(output.g + shaderHalf(value * 0.125));
    output.b = shaderHalf(output.b + shaderHalf(shaderHalf(float(width) / 32.0) * 0.125));
    output.a = shaderHalf(shaderHalf(0.375 + shaderHalf(pixel.a * 0.25)) +
                          shaderHalf(shaderHalf(arguments._color_tint.a) * 0.125));
    return shaderHalf(output * shaderHalf(arguments.gain));
}

float4 MIXED_ENTRY(FragmentInput input) : SV_Target0
{
    float2 position = input.shaderPosition;
    float4 packet = mixedPacket(position);
#if MIXED_MODE == 0
    return packet;
#elif MIXED_MODE == 3
    return sampleLayer(arguments._drawingContext, sourceTexture, sourceSampler,
                       position + packet.rg * 2.0 - 0.5);
#else
#if MIXED_MODE == 1
    float4 color = shaderHalf(sourceTexture.Sample(sourceSampler, input.textureCoordinate));
#else
    float4 color = sampleLayer(arguments._drawingContext, sourceTexture, sourceSampler, position);
#endif
    return shaderHalf(shaderHalf(color * 0.25) + shaderHalf(packet * 0.75));
#endif
}
