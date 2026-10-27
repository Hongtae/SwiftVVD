//
//  File: srgb8_sampling.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

float4 sampleSRGB8LinearPixel(float2 coordinate)
{
    uint width, height;
    imageTexture.GetDimensions(width, height);
    float2 scaled = coordinate - 0.5;
    int2 lower = int2(floor(scaled)), upper = int2(width, height) - 1;
    uint2 weight = uint2(floor(frac(scaled) * 256.0 + 0.5));
    uint3 a = srgb12Codes(imageTexture.Load(int3(clamp(lower, int2(0, 0), upper), 0)).rgb);
    uint3 b = srgb12Codes(imageTexture.Load(int3(clamp(lower + int2(1, 0), int2(0, 0), upper), 0)).rgb);
    uint3 c = srgb12Codes(imageTexture.Load(int3(clamp(lower + int2(0, 1), int2(0, 0), upper), 0)).rgb);
    uint3 d = srgb12Codes(imageTexture.Load(int3(clamp(lower + int2(1, 1), int2(0, 0), upper), 0)).rgb);
    uint3 first = a * (256u - weight.x) + b * weight.x;
    uint3 last = c * (256u - weight.x) + d * weight.x;
    uint3 code = (first * (256u - weight.y) + last * weight.y + 32768u) >> 16u;
    return float4(srgb12Half(code), sampleRGBA8LinearPixel(imageTexture, coordinate).a);
}
