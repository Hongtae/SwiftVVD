//
//  File: path_edges_task.vert.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "path_curve.hlsli"
#include "float32_fma.hlsli"

struct PathEdgeVertex {
    float4 position : SV_Position;
    nointerpolation int4 endpoints : TEXCOORD0;
};

bool clip_edge_axis(float a, float b, inout float first, inout float last) {
    float delta = b - a;
    if (delta == 0) return abs(a) <= 1;
    float2 limits = (float2(-1, 1) - a) / delta;
    first = max(first, min(limits.x, limits.y));
    last = min(last, max(limits.x, limits.y));
    return first < last;
}

int2 edge_endpoint(float2 ndc, float2 scale, float2 origin) {
    float2 pixel = float2(fused_multiply_add(ndc.x, scale.x, origin.x),
                          fused_multiply_add(ndc.y, scale.y, origin.y));
    return int2(round(pixel * 256));
}

PathEdgeVertex path_edges_task(uint vertex_id : SV_VertexID, uint instance_id : SV_InstanceID) {
    uint edge_index = instance_id * 13 + (vertex_id >> 2);
    uint corner = vertex_id & 3;
    bool first_valid, last_valid;
    float4 a = path_curve_position(edge_index, 0, first_valid);
    float4 b = path_curve_position(edge_index, 1, last_valid);
    PathEdgeVertex output;
    output.position = float4(-2, -2, 0, 1);
    output.endpoints = 0;
    if (!first_valid || !last_valid) return output;

    float2 start = a.xy;
    float2 end = b.xy;
    if (!all(isfinite(start)) || !all(isfinite(end))) return output;
    if (any(abs(start) > 1) || any(abs(end) > 1)) {
        float first = 0, last = 1;
        if (!clip_edge_axis(start.x, end.x, first, last) ||
            !clip_edge_axis(start.y, end.y, first, last)) return output;
        float2 delta = end - start;
        end = mad(last, delta, start);
        start = mad(first, delta, start);
    }
    float2 scale = globals.viewport_size * float2(0.5, -0.5);
    float2 origin = globals.viewport_origin + float2(scale.x, -scale.y);
    int2 first_grid = edge_endpoint(start, scale, origin);
    int2 last_grid = edge_endpoint(end, scale, origin);
    if (all(first_grid == last_grid)) return output;

    // Enclose the pixel diamonds that the fragment test can accept.
    float2 axis = normalize(float2(last_grid - first_grid));
    float2 normal = float2(-axis.y, axis.x);
    float2 vertex_pixel = corner < 2 ? float2(first_grid) / 256 - 0.75 * axis
                                    : float2(last_grid) / 256 + 0.75 * axis;
    // The shared strip visits corners in order 1, 0, 2, 3.
    vertex_pixel += corner == 0 || corner == 3 ? 0.75 * normal : -0.75 * normal;
    output.position = float4((vertex_pixel - origin) / scale, a.z, 1);
    output.endpoints = int4(first_grid, last_grid);
    return output;
}
