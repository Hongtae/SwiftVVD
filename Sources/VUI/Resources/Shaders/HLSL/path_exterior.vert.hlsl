//
//  File: path_exterior.vert.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "float32_fma.hlsli"
#include "path_edge_reciprocal.hlsli"

struct PathGlobals {
    float2 matrix0;
    float2 matrix1;
    float2 matrix2;
    float2 pixel_scale;
    float2 center;
    float depth;
    float right_edge;
    float border;
    uint contains_lines;
};
[[vk::push_constant]] ConstantBuffer<PathGlobals> globals;
[[vk::binding(0, 0)]] ByteAddressBuffer segments;

struct ExteriorVertex {
    float4 position : SV_Position;
    nointerpolation float2 bounds : TEXCOORD0;
    nointerpolation float3 edge : TEXCOORD1;
};

ExteriorVertex path_exterior(uint vertex_id : SV_VertexID, uint instance_id : SV_InstanceID) {
    uint edge_id = instance_id * 13 + (vertex_id >> 2);
    uint corner = vertex_id & 3;
    float2 p0 = 0, p1 = 0;
    bool valid = false;
    if (globals.contains_lines != 0) {
        if (int(edge_id) < int(segments.Load(0))) {
            p0 = asfloat(segments.Load2((edge_id + 1) * 8));
            p1 = asfloat(segments.Load2((edge_id + 2) * 8));
            valid = (asuint(p0.x) & 0x7f800000) != 0x7f800000 &&
                    (asuint(p1.x) & 0x7f800000) != 0x7f800000;
        }
    } else {
        int count = int(segments.Load(0));
        if (int(edge_id) < int(segments.Load(4))) {
            uint offset = 32;
            while (count > 1) {
                int middle = count >> 1;
                if (int(segments.Load(offset + middle * 32)) > int(edge_id)) {
                    count = middle;
                } else {
                    offset += middle * 32;
                    count -= middle;
                }
            }
            float2 control1 = asfloat(segments.Load2(offset + 8));
            valid = (asuint(control1.x) & 0x7f800000) != 0x7f800000;
            if (valid) {
                float2 start = asfloat(segments.Load2(offset - 8));
                float2 control2 = asfloat(segments.Load2(offset + 16));
                float2 end = asfloat(segments.Load2(offset + 24));
                float2 first = control1 - start;
                float2 second = control2 - control1;
                float2 third = end - control2;
                float2 linear_coefficient = first * 3;
                float2 quadratic = (second - first) * 3;
                float2 cubic = first + mad(second, -2, third);
                int index = int(edge_id) - int(segments.Load(offset));
                float step = asfloat(segments.Load(offset + 4));
                float t0 = step * float(index);
                float t1 = step * float(index + 1);
                p0 = mad(mad(mad(cubic, t0, quadratic), t0, linear_coefficient), t0, start);
                p1 = mad(mad(mad(cubic, t1, quadratic), t1, linear_coefficient), t1, start);
            }
        }
    }
    ExteriorVertex output;
    output.position = float4(-2, -2, 0, 1);
    output.bounds = 0;
    output.edge = 0;
    if (!valid) return output;
    p0 = mad(p0.x, globals.matrix0, mad(p0.y, globals.matrix1, globals.matrix2));
    p1 = mad(p1.x, globals.matrix0, mad(p1.y, globals.matrix1, globals.matrix2));
    float2 delta = p1 - p0;
    if (!(abs(delta.y) > 0.0001)) return output;
    float slope = divide_path_edge(delta.x, delta.y);
    // Round the intercept once using the rounded slope.
    float intercept = fused_multiply_add(p0.y, -slope, p0.x);
    bool positive = delta.y > 0;
    float2 bounds = positive ? float2(p0.y, p1.y) : float2(p1.y, p0.y);
    float2 sides = float2(min(p0.x, p1.x) - 0.5, globals.right_edge + 0.5);
    float2 clip_x = mad(sides, globals.pixel_scale.x, -1);
    // A strip crossing both clip planes can lose the entire visible span
    // in float interpolation. Reject only when neither endpoint distinguishes
    // the two planes, before the rasterizer clips each triangle separately.
    if (clip_x.x < -1 && clip_x.y > 1) {
        uint2 to_left = asuint(-1 - clip_x);
        uint2 to_right = asuint(1 - clip_x);
        if (all(to_left == to_right)) return output;
    }
    float y = corner < 2 ? bounds.x - 0.5 : bounds.y + 0.5;
    output.position = float4(corner == 0 || corner == 3 ? clip_x.x : clip_x.y,
                             mad(y, -globals.pixel_scale.y, 1),
                             globals.depth * 2.3283064365386963e-10, 1);
    output.bounds = bounds;
    output.edge = float3(slope, intercept, positive ? 1 : -1);
    return output;
}
