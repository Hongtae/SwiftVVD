//
//  File: primitive_raster_position.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

float primitive_raster_pixel(float value) {
    // Larger Float values already lie on this grid. Avoid losing their low
    // integer bit when adding the half-cell rounding operand.
    if (abs(value) >= 32768) return value;
    float magnitude = floor(mad(abs(value), 256, 0.5)) * (1.0 / 256);
    return asfloat(asuint(magnitude) | (asuint(value) & 0x80000000));
}

float2 primitive_raster_position(float2 position, float4 viewport, float2 rasterSize) {
    float2 scale = viewport.zw * float2(0.5, -0.5);
    float2 origin = viewport.xy + viewport.zw * 0.5;
    float2 pixel = mad(position, scale, origin);
    pixel = float2(primitive_raster_pixel(pixel.x), primitive_raster_pixel(pixel.y));
    return (pixel - (viewport.xy + rasterSize * 0.5)) / (rasterSize * float2(0.5, -0.5));
}
