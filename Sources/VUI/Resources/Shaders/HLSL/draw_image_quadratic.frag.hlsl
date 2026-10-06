//
//  File: draw_image_quadratic.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "image.hlsli"

struct Constants
{
    float4 samplingBounds;
};

[[vk::push_constant]] ConstantBuffer<Constants> constants;

half4 draw_image_quadratic(FragmentInput input) : SV_Target0
{
    uint width, height;
    imageTexture.GetDimensions(width, height);
    float2 size = float2(width, height);
    float2 pixel = input.textureCoordinate * size;
    float2 base = floor(pixel);
    half2 fraction = half2(pixel - base);
    half2 square = fraction * fraction;
    half2 numerator = (fraction - square) + half(0.5);
    half2 weight = mad(square, half(-0.5), half(1.0));
    float2 first = clamp(base - 0.5 + float2(numerator / weight),
                         constants.samplingBounds.xy, constants.samplingBounds.zw);
    float2 second = clamp(base + 1.5,
                          constants.samplingBounds.xy, constants.samplingBounds.zw);
    half4 a = half4(imageTexture.SampleLevel(imageSampler, first, 0));
    half4 b = half4(imageTexture.SampleLevel(imageSampler, float2(second.x, first.y), 0));
    half4 c = half4(imageTexture.SampleLevel(imageSampler, float2(first.x, second.y), 0));
    half4 d = half4(imageTexture.SampleLevel(imageSampler, second, 0));
    half4 upper = mad(weight.x, a, mad(weight.x, -b, b));
    half4 lower = mad(weight.x, c, mad(weight.x, -d, d));
    half4 sample = mad(weight.y, upper, mad(weight.y, -lower, lower));
    return sample * half4(input.color);
}
