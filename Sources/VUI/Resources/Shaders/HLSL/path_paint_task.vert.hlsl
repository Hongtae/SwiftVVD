//
//  File: path_paint_task.vert.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

struct PathPlane {
    float4 axes;
    float2 origin;
    float depth;
};
[[vk::push_constant]] ConstantBuffer<PathPlane> plane;

float4 path_paint_task(uint id : SV_VertexID) : SV_Position {
    const float2 corners[4] = { float2(0, 0), float2(1, 0), float2(1, 1), float2(0, 1) };
    float2 uv = corners[id];
    float2 position = mad(uv.x, plane.axes.xy, mad(uv.y, plane.axes.zw, plane.origin));
    return float4(position, plane.depth * 2.3283064365386963e-10, 1);
}
