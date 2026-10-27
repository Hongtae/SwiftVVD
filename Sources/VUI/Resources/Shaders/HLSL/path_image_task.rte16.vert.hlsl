//
//  File: path_image_task.rte16.vert.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "path_image_task.hlsli"

ImageInput path_image_task(uint id : SV_VertexID) {
    const float2 corners[4] = { float2(0, 0), float2(1, 0), float2(1, 1), float2(0, 1) };
    float2 uv = corners[id];
    float2 p = mad(uv.x, paint.axes.xy, mad(uv.y, paint.axes.zw, paint.origin));
    ImageInput result;
    result.position = float4(p, paint.depth * 2.3283064365386963e-10, 1);
    float2 coordinate = mad(p.x, float2(paint.m00, paint.m01),
        mad(p.y, float2(paint.m10, paint.m11), float2(paint.m20, paint.m21)));
    result.coordinate = (coordinate - float2(paint.windowX, paint.windowY)) /
        float2(paint.windowWidth, paint.windowHeight);
    return result;
}
