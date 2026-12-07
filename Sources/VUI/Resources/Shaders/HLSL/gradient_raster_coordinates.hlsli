//
//  File: gradient_raster_coordinates.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

[[vk::binding(2, 0)]] StructuredBuffer<uint> rasterCoordinates;

float2 gradientRasterCoordinate(float2 position, float2 coordinate)
{
    uint2 start = uint2(rasterCoordinates[0], rasterCoordinates[1]);
    uint2 extent = uint2(rasterCoordinates[2], rasterCoordinates[3]);
    uint2 pixel = uint2(position) - start;
    if (any(pixel >= extent)) return coordinate;
    return asfloat(uint2(rasterCoordinates[4 + pixel.x],
                         rasterCoordinates[4 + extent.x + pixel.y]));
}
