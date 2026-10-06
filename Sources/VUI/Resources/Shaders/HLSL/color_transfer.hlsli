//
//  File: color_transfer.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

float3 srgbToLinear(float3 color)
{
    float3 magnitude = abs(color);
    float3 low = magnitude / 12.92;
    float3 high = pow((magnitude + 0.055) / 1.055, 2.4);
    return sign(color) * float3(magnitude.r <= 0.04045 ? low.r : high.r,
                               magnitude.g <= 0.04045 ? low.g : high.g,
                               magnitude.b <= 0.04045 ? low.b : high.b);
}

float3 linearToSrgb(float3 color)
{
    float3 magnitude = abs(color);
    float3 low = magnitude * 12.92;
    float3 high = 1.055 * pow(magnitude, 1.0 / 2.4) - 0.055;
    return sign(color) * float3(magnitude.r <= 0.0031308 ? low.r : high.r,
                               magnitude.g <= 0.0031308 ? low.g : high.g,
                               magnitude.b <= 0.0031308 ? low.b : high.b);
}

float4 premultipliedLinearToSrgb(float4 color)
{
    if (color.a == 0.0) return 0.0;
    return float4(linearToSrgb(color.rgb / color.a) * color.a, color.a);
}
