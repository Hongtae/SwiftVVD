//
//  File: path_curve.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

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
    float2 viewport_size;
    float2 viewport_origin;
    float2 raster_size;
    float2 raster_origin;
};
[[vk::push_constant]] ConstantBuffer<PathGlobals> globals;
[[vk::binding(0, 0)]] ByteAddressBuffer segments;

float path_raster_snap(float value) {
    if (abs(value) >= 32768) return value;
    precise float scaled = abs(value) * 256;
    float integral = floor(scaled);
    float fraction = scaled - integral;
    float rounded = (integral + (fraction >= 0.5 ? 1 : 0)) * (1.0 / 256);
    return asfloat(asuint(rounded) | (asuint(value) & 0x80000000));
}

float4 path_raster_position(float4 position) {
    if (globals.raster_size.x == 0) return position;
    float2 scale = globals.viewport_size * float2(0.5, -0.5);
    float2 origin = globals.viewport_origin + float2(scale.x, -scale.y);
    precise float2 pixel = mad(position.xy, scale, origin);
    pixel = float2(path_raster_snap(pixel.x), path_raster_snap(pixel.y));
    float2 raster_scale = globals.raster_size * float2(0.5, -0.5);
    position.xy = (pixel - (globals.raster_origin + float2(raster_scale.x, -raster_scale.y))) / raster_scale;
    return position;
}

// Edge marking and interior triangles share Bernstein evaluation. The
// exterior integration uses a different polynomial evaluation order.
float4 path_curve_position(uint edge_id, uint endpoint, out bool valid) {
    float2 position = globals.center;
    valid = endpoint == 2;
    if (endpoint != 2 && globals.contains_lines != 0) {
        if (int(edge_id) < int(segments.Load(0))) {
            float2 p0 = asfloat(segments.Load2((edge_id + 1) * 8));
            float2 p1 = asfloat(segments.Load2((edge_id + 2) * 8));
            valid = (asuint(p0.x) & 0x7f800000) != 0x7f800000 &&
                    (asuint(p1.x) & 0x7f800000) != 0x7f800000;
            position = endpoint == 0 ? p0 : p1;
        }
    } else if (endpoint != 2) {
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
                int index = int(edge_id) - int(segments.Load(offset)) + int(endpoint);
                precise float t = asfloat(segments.Load(offset + 4)) * float(index);
                precise float u = 1 - t;
                precise float u2 = u * u;
                precise float u3 = u * u2;
                precise float factor = (t * 3) * u;
                precise float2 control = mad(u, control1, t * control2);
                precise float2 value = mad(u3, start, factor * control);
                precise float t2 = t * t;
                precise float t3 = t * t2;
                position = mad(t3, end, value);
            }
        }
    }
    if (!valid) return float4(-2, -2, 0, 1);
    position = mad(position.x, globals.matrix0, mad(position.y, globals.matrix1, globals.matrix2));
    return path_raster_position(float4(mad(position.x, globals.pixel_scale.x, -1),
                  mad(position.y, -globals.pixel_scale.y, 1),
                  globals.depth * 2.3283064365386963e-10, 1));
}

float4 path_curve_position(uint edge_id, uint endpoint) {
    bool valid;
    return path_curve_position(edge_id, endpoint, valid);
}
