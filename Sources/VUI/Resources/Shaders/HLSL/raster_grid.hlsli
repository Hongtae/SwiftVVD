//
//  File: raster_grid.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

// Quantize positions in framebuffer space while keeping coverage varyings
// at the original vertices. Round ties away from zero on either axis.
float raster_grid_snap(float value) {
    if (abs(value) >= 32768) return value;
    precise float scaled = abs(value) * 256;
    float integral = floor(scaled);
    float fraction = scaled - integral;
    float rounded = (integral + (fraction >= 0.5 ? 1 : 0)) * (1.0 / 256);
    return asfloat(asuint(rounded) | (asuint(value) & 0x80000000));
}

float2 raster_grid_pixel(float2 position, float2 viewport_size, float2 viewport_origin) {
    float2 scale = viewport_size * float2(0.5, -0.5);
    float2 origin = viewport_origin + float2(scale.x, -scale.y);
    precise float2 pixel = mad(position, scale, origin);
    return float2(raster_grid_snap(pixel.x), raster_grid_snap(pixel.y));
}

float2 raster_grid_position(float2 pixel, float2 size, float2 origin) {
    float2 scale = size * float2(0.5, -0.5);
    return (pixel - (origin + float2(scale.x, -scale.y))) / scale;
}
