//
//  File: image_mapping.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

struct Constants
{
    float2 firstCaps;
    float2 lastCaps;
    float2 trailingOffset;
    float2 centerScale;
    float2 centerOffset;
    float2 orientationX;
    float2 orientationY;
    float2 orientationOffset;
    uint mode;
    uint usesImageAlpha;
#ifdef IMAGE_PRIMITIVE
    [[vk::offset(80)]] float4 tint;
    float2 edges;
    uint kind;
    uint flags;
    float4 viewportToClip;
#endif
};

[[vk::push_constant]] ConstantBuffer<Constants> constants;

float2 imageCoordinate(float2 coordinate)
{
#ifdef IMAGE_TILE_PLANE
    // Prepared tile coordinates already include the paint orientation.
    if ((constants.flags & (1u << 17)) == 0)
#endif
        coordinate = mad(coordinate.x, constants.orientationX,
                         mad(coordinate.y, constants.orientationY, constants.orientationOffset));
    float2 uv = coordinate;
    if (constants.mode == 2)
        uv = frac(uv);
    else if (constants.mode != 3)
    {
        float2 center = constants.mode == 1
            ? uv + constants.centerScale * trunc((uv - constants.firstCaps) * constants.centerOffset)
            : mad(uv, constants.centerScale, constants.centerOffset);
        uv = select(uv < constants.lastCaps, center, uv + constants.trailingOffset);
        uv = select(coordinate < constants.firstCaps, coordinate, uv);
    }
    return uv;
}
