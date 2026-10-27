//
//  File: image_filtering.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef IMAGE_FILTERING_HLSLI
#define IMAGE_FILTERING_HLSLI

// The caller admits only linear, single-level RGBA8 UNORM textures. Integer
// weights keep texel interpolation independent of the hardware sampler.
float4 sampleRGBA8LinearCoordinates(Texture2D<float4> source,
                                    float2 coordinate, bool normalized)
{
    uint width, height;
    source.GetDimensions(width, height);
    float2 scaled = normalized
        ? coordinate * float2(width, height) - 0.5 : coordinate - 0.5;
    int2 lower = int2(floor(scaled));
    float2 fraction = frac(scaled);
    int2 upperBound = int2(width, height) - 1;
    float4 a = source.Load(int3(clamp(lower, int2(0, 0), upperBound), 0));
    float4 b = source.Load(int3(clamp(lower + int2(1, 0), int2(0, 0), upperBound), 0));
    float4 c = source.Load(int3(clamp(lower + int2(0, 1), int2(0, 0), upperBound), 0));
    float4 d = source.Load(int3(clamp(lower + int2(1, 1), int2(0, 0), upperBound), 0));
    uint2 weight = uint2(floor(fraction * 256 + 0.5));
    uint4 first = uint4(round(a * 255)) * (256u - weight.x)
        + uint4(round(b * 255)) * weight.x;
    uint4 last = uint4(round(c * 255)) * (256u - weight.x)
        + uint4(round(d * 255)) * weight.x;
    uint4 sum = first * (256u - weight.y) + last * weight.y;
    return float4((sum + 2048u) >> 12u) / 4080.0;
}

float4 sampleRGBA8Linear(Texture2D<float4> source, float2 coordinate)
{
    return sampleRGBA8LinearCoordinates(source, coordinate, true);
}

float4 sampleRGBA8LinearPixel(Texture2D<float4> source, float2 coordinate)
{
    return sampleRGBA8LinearCoordinates(source, coordinate, false);
}

#endif
