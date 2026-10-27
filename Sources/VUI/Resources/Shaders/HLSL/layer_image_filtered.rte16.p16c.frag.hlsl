//
//  File: layer_image_filtered.rte16.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef COLOR_OUTPUT
#define COLOR_OUTPUT SV_Target0
#endif

#include "image.hlsli"
#include "layer_image_dither.hlsli"

#ifdef LAYER_IMAGE_MASKED
[[vk::input_attachment_index(1)]] [[vk::binding(8, 0)]] SubpassInput<float2> clipInput;
#endif

struct Constants
{
    float4 window;
    half4 tint;
    uint channels;
    float noiseOffsetX;
    float noiseOffsetY;
#ifdef LAYER_IMAGE_COVERAGE_DEPTH
    float depth;
#endif
};
[[vk::push_constant]] ConstantBuffer<Constants> constants;

float4 linearImageSample(float2 position, uint2 size)
{
    float2 origin = floor(position - 0.5);
    float2 fraction = position - 0.5 - origin;
    int2 base = int2(origin);
    int2 last = int2(size) - 1;
    // Read texels explicitly so interpolation does not depend on a backend's
    // texture-filter precision for normalized integer textures.
    float4 a = imageTexture.Load(int3(clamp(base, int2(0, 0), last), 0));
    float4 b = imageTexture.Load(int3(clamp(base + int2(1, 0), int2(0, 0), last), 0));
    float4 c = imageTexture.Load(int3(clamp(base + int2(0, 1), int2(0, 0), last), 0));
    float4 d = imageTexture.Load(int3(clamp(base + int2(1, 1), int2(0, 0), last), 0));
    float4 upper = mad(fraction.x, b - a, a);
    float4 lower = mad(fraction.x, d - c, c);
    return mad(fraction.y, lower - upper, upper);
}

float4 layer_image_filtered(FragmentInput input, float4 position : SV_Position) : COLOR_OUTPUT
{
    uint width, height;
    imageTexture.GetDimensions(width, height);
    float2 pixel = input.textureCoordinate * float2(width, height);
    float2 base = floor(pixel);
    half2 t = half2(pixel - base);
    half2 square = t * t;
    half2 numerator = t - square;
    numerator += half(0.5);
    half2 weight = mad(square, half2(-0.5, -0.5), half2(1, 1));
    half2 ratio = numerator / weight;
    float2 first = clamp(base - 0.5 + float2(ratio), constants.window.xy, constants.window.zw);
    float2 second = clamp(base + 1.5, constants.window.xy, constants.window.zw);
    uint2 size = uint2(width, height);
    half4 a = half4(linearImageSample(first, size));
    half4 b = half4(linearImageSample(float2(second.x, first.y), size));
    half4 c = half4(linearImageSample(float2(first.x, second.y), size));
    half4 d = half4(linearImageSample(second, size));
    half4 upper = mad(weight.x, a, mad(weight.x, -b, b));
    half4 lower = mad(weight.x, c, mad(weight.x, -d, d));
    half4 color = mad(weight.y, upper, mad(weight.y, -lower, lower));
    if ((constants.channels & 1) != 0) color = color.rrrr;
    if ((constants.channels & 4) != 0)
        color = ditherLayerImage(color,
            position.xy + float2(constants.noiseOffsetX, constants.noiseOffsetY));
    color *= constants.tint;
#ifdef LAYER_IMAGE_MASKED
    color *= half(clipInput.SubpassLoad().r);
#endif
    return float4((constants.channels & 2) != 0 ? color.aaaa : color);
}
