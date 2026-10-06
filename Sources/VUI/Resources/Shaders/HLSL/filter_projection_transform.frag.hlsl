//
//  File: filter_projection_transform.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "image.hlsli"

struct Constants
{
    // row_major preserves the CPU-side field order in the Vulkan push constant.
    row_major float3x3 matrix;
    uint quadraticSampling;
};

[[vk::push_constant]] ConstantBuffer<Constants> constants;

float2 halfValue(float2 x) { return f16tof32(f32tof16(x) & 0xffffu); }
float4 halfColor(float4 x) { return f16tof32(f32tof16(x) & 0xffffu); }

float4 sampleQuadratic(float2 uv)
{
    uint width, height;
    imageTexture.GetDimensions(width, height);
    float2 size = float2(width, height);
    float2 pixel = uv * size;
    float2 base = floor(pixel);
    float2 fraction = halfValue(pixel - base);
    float2 square = halfValue(fraction * fraction);
    float2 numerator = halfValue(halfValue(fraction - square) + 0.5);
    float2 weight = halfValue(mad(square, -0.5, 1.0));
    float2 first = (base - 0.5 + halfValue(numerator / weight)) / size;
    float2 second = (base + 1.5) / size;
    float4 a = halfColor(sampleImage(first));
    float4 b = halfColor(sampleImage(float2(second.x, first.y)));
    float4 c = halfColor(sampleImage(float2(first.x, second.y)));
    float4 d = halfColor(sampleImage(second));
    float4 upper = halfColor(mad(weight.x, a, halfColor(mad(weight.x, -b, b))));
    float4 lower = halfColor(mad(weight.x, c, halfColor(mad(weight.x, -d, d))));
    return halfColor(mad(weight.y, upper, halfColor(mad(weight.y, -lower, lower))));
}

float4 filter_projection_transform(FragmentInput input) : SV_Target0
{
    // This ordering emits the same row-vector transform as the fixed pipeline contract.
    float3 projected = mul(constants.matrix, float3(input.textureCoordinate, 1.0));
    float2 uv = projected.xy / projected.z;
    float4 color = constants.quadraticSampling != 0
        ? sampleQuadratic(uv) : sampleImage(uv);
    return color * input.color;
}
