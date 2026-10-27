//
//  File: layer_image_dither.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

[[vk::binding(1, 0)]] StructuredBuffer<uint> imageNoiseSamples;

half4 ditherLayerImage(half4 color, float2 position)
{
    uint2 pixel = uint2(int2(floor(position))) & 31u;
    uint packed = imageNoiseSamples[pixel.y * 32u + pixel.x];
    half3 noise = half3(float3(
        (packed >> 16) & 255u, (packed >> 8) & 255u, packed & 255u) / 255.0);
    half3 offset = mad(noise, half(f16tof32(0x2004)), half(f16tof32(0x9c04)));
    color.rgb = mad(offset, color.a, color.rgb);
    return color;
}
