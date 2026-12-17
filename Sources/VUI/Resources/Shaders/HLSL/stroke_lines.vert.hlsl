//
//  File: stroke_lines.vert.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "stroke_input.hlsli"

struct StrokeLinesVertex {
    float4 position : SV_Position;
    [[vk::location(0)]] float2 stroke_position : TEXCOORD0;
    [[vk::location(1)]] float2 stroke_radius : TEXCOORD1;
    [[vk::location(2)]] float stroke_length : TEXCOORD2;
    [[vk::location(3)]] float2 stroke_caps : TEXCOORD3;
#ifdef STROKE_TASK
    [[vk::location(4)]] nointerpolation uint4 raster : TEXCOORD4;
#endif
};

#ifndef STROKE_VERTEX_ENTRY
#define STROKE_VERTEX_ENTRY stroke_lines
#endif

#ifdef STROKE_TASK
StrokeLinesVertex STROKE_VERTEX_ENTRY(uint instance : SV_InstanceID, uint vid : SV_VertexID) {
    StrokeInput input = (StrokeInput)0;
    input.previous = stroke_point(instance);
    input.anchor = stroke_point(instance + 1);
    input.next = stroke_point(instance + 2);
    input.following = stroke_point(instance + 3);
#else
StrokeLinesVertex STROKE_VERTEX_ENTRY(StrokeInput input, uint vid : SV_VertexID) {
#endif
    if (min(input.anchor.w, input.next.w) < 0) {
        StrokeLinesVertex result = (StrokeLinesVertex)0;
        result.position = float4(-1, -1, 0, 1);
        return result;
    }
    float2 segment = input.next.xy - input.anchor.xy;
    float squared_length = dot(segment, segment);
    precise float length_value = squared_length > 0 ? squared_length * rsqrt(squared_length) : 0;
    float2 direction = normalize(length_value > 0 ? segment : input.anchor.xy - input.previous.xy);
#ifdef STROKE_TASK
    uint4 raster = 0;
    if (globals.raster_offset != 0) {
        raster = points.Load4(globals.raster_offset + instance * 16);
        if (raster.x != 0) {
            length_value = asfloat(raster.y);
            direction = sign(segment);
            bool hasDirection = (raster.x & STROKE_DIRECTION) != 0;
            if (hasDirection) {
                direction *= asfloat(points.Load((raster.x & STROKE_WORD_MASK) * 4));
            }
            // A short run stores every center. Long runs keep only the
            // padded endpoints, followed by the perpendicular samples.
            uint size = (raster.z >> 16) - (raster.z & 0xffff) + 1;
            uint tail = uint(ceil(input.anchor.z + 0.5)) + 1;
            bool grid = (raster.w & STROKE_GRID) != 0;
            uint start = (raster.x & STROKE_WORD_MASK) + (hasDirection ? 2u : 0u);
            raster.y = start + (grid ? size : min(size, 2 * tail));
        } else if (raster.y != 0) {
            length_value = asfloat(raster.y);
            direction = sign(segment) * asfloat(raster.z);
        }
    }
#endif
    bool2 caps = bool2(input.previous.w == -3, input.following.w == -3);
    float2 origin = input.anchor.xy;
    if (globals.cap_kind == 2 && caps.x && length_value > globals.recip_scale) {
        origin += globals.recip_scale * direction;
        length_value -= globals.recip_scale;
    }
    if (globals.cap_kind == 2 && caps.y && length_value > globals.recip_scale) length_value -= globals.recip_scale;
    bool at_start = vid == 0 || vid == 3;
    bool cap = at_start ? caps.x : caps.y;
    bool smooth = (at_start ? input.anchor.w : input.next.w) == 1;
    float2 adjacent = at_start ? input.anchor.xy - input.previous.xy
                              : input.following.xy - input.next.xy;
    float2 adjacent_direction = normalize(adjacent);
    float radius = mad(globals.recip_scale, 0.5, max(input.anchor.z, input.next.z));
    float2 normal = perpendicular(direction);
    float2 offset;
    if (!cap && smooth && dot(-adjacent_direction, direction) < 0) {
        float2 bisector = perpendicular(normalize(direction + adjacent_direction));
        float extent = radius / dot(normal, bisector);
#ifdef STROKE_TASK
        bool hasDirection = (raster.x & STROKE_DIRECTION) != 0;
        if ((hasDirection || (raster.x == 0 && raster.y != 0)) &&
            ((segment.x == 0 && adjacent.x == 0) || (segment.y == 0 && adjacent.y == 0))) {
            bisector = sign(normal);
            uint reciprocal = hasDirection ? points.Load(((raster.x & STROKE_WORD_MASK) + 1) * 4) : raster.w;
            extent = radius * asfloat(reciprocal);
        }
#endif
        float along = at_start ? -globals.recip_scale * 0.5
                               : mad(globals.recip_scale, 0.5, length_value);
        offset = mad(along, direction, (vid > 1 ? extent : -extent) * bisector);
    } else {
        bool extends = smooth || cap;
        float along = extends ? (at_start ? -radius : length_value + radius)
                              : (at_start ? 0 : length_value);
        offset = mad(along, direction, (vid > 1 ? radius : -radius) * normal);
    }
    StrokeLinesVertex result;
    result.position = stroke_position(origin + offset);
    result.stroke_position = float2(dot(offset, direction), dot(offset, normal));
    result.stroke_radius = float2(input.anchor.z, input.next.z);
    result.stroke_length = length_value;
    result.stroke_caps = float2(caps);
#ifdef STROKE_TASK
    result.raster = raster;
#endif
    return result;
}
