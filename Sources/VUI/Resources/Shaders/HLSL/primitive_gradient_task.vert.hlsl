//
//  File: primitive_gradient_task.vert.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "primitive_gradient_task.hlsli"
#include "primitive_raster_position.hlsli"

GradientInput primitive_gradient_task(uint id : SV_VertexID) {
    const float2 corners[4] = { float2(0, 0), float2(1, 0), float2(1, 1), float2(0, 1) };
    float2 uv = corners[id & 3];
    if (id > 3) uv += (1 - uv * 2) * paint.insets[id & 3] / float2(paint.unitWidth, 1);
    float2 p = mad(uv.x, paint.axes.xy, mad(uv.y, paint.axes.zw, paint.origin));
    GradientInput result;
    float2 position = p;
    if (paint.rasterWidth > 0 || (((paint.state >> 6) & 15) == 2 && paint.strokeRadius > 0))
        position = primitive_raster_position(p,
            float4(paint.viewportX, paint.viewportY, paint.viewportWidth, paint.viewportHeight),
            paint.rasterWidth > 0 ? float2(paint.rasterWidth, paint.rasterHeight)
                                 : float2(paint.viewportWidth, paint.viewportHeight));
    result.position = float4(position, paint.depth * 2.3283064365386963e-10, 1);
    result.coordinate = mad(p.x, float2(paint.m00, paint.m01),
        mad(p.y, float2(paint.m10, paint.m11), float2(paint.m20, paint.m21)));
    result.primitivePosition = (uv - 0.5) * float2(paint.unitWidth, 1);
    return result;
}
