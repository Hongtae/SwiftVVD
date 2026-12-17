//
//  File: stroke_joins.vert.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "stroke_input.hlsli"

struct StrokeJoinsVertex {
    float4 position : SV_Position;
    float4 stroke_line0 : TEXCOORD0;
    float4 stroke_line1 : TEXCOORD1;
    float2 stroke_position : TEXCOORD2;
    float4 stroke_line2 : TEXCOORD3;
    float stroke_join : TEXCOORD4;
#ifdef STROKE_TASK
    nointerpolation float2 anchor : TEXCOORD5;
#endif
};

#ifndef STROKE_VERTEX_ENTRY
#define STROKE_VERTEX_ENTRY stroke_joins
#endif

#ifdef STROKE_TASK
StrokeJoinsVertex STROKE_VERTEX_ENTRY(uint instance : SV_InstanceID, uint vid : SV_VertexID) {
    StrokeInput input = (StrokeInput)0;
    input.previous = stroke_point(instance);
    input.anchor = stroke_point(instance + 1);
    input.next = stroke_point(instance + 2);
#else
StrokeJoinsVertex STROKE_VERTEX_ENTRY(StrokeInput input, uint vid : SV_VertexID) {
#endif
    StrokeJoinsVertex result = (StrokeJoinsVertex)0;
    result.position = float4(-1, -1, 0, 1);
    result.stroke_join = input.anchor.w;
#ifdef STROKE_TASK
    result.anchor = input.anchor.xy;
#endif
    if (input.anchor.w != 0 && input.anchor.w != 2 && input.anchor.w != -2) return result;
    float2 incoming = normalize(input.anchor.xy - input.previous.xy);
    float2 outgoing = normalize(input.next.xy - input.anchor.xy);
    if (input.anchor.w == -2 && globals.cap_kind == 2) {
        bool at_start = input.previous.w == -3;
        float2 tangent = at_start ? incoming : -outgoing;
        float2 direction = at_start ? outgoing : -incoming;
        float radius = at_start ? input.next.z : input.previous.z;
        float2 origin = at_start ? input.next.xy : input.previous.xy;
        float length_value = length(input.anchor.xy - origin) * 2;
        float sign = dot(tangent, direction) > 0 ? 1 : -1;
        if (!(dot(perpendicular(tangent), direction) > 0)) sign = -sign;
        bool positive = sign > 0;
        float2 normal = perpendicular(direction);
        float2 edge = (positive ? radius : -radius) * normal;
        float2 opposite = -edge;
        float2 back0 = mad(-length_value, direction, opposite);
        float2 back1 = mad(-length_value, direction, edge);
        float2 a = normalize(back0 - edge);
        float2 b = normalize(opposite - back0);
        float2 c = normalize(back1 - edge);
        result.stroke_line0 = float4(edge, positive ? a : -a);
        result.stroke_line1 = float4(back0, positive ? b : -b);
        result.stroke_line2 = float4(edge, positive ? c : -c);
        float across = vid == 1 || vid == 2 ? radius + globals.recip_scale : -radius - globals.recip_scale;
        if (!positive) across = -across;
        float along = vid > 1 ? length_value + globals.recip_scale : -globals.recip_scale;
        float2 offset = mad(-along, direction, across * normal);
        result.position = stroke_position(origin + offset);
        result.stroke_position = offset;
        return result;
    }
    bool positive = dot(perpendicular(outgoing), incoming) > 0;
    float signed_radius = positive ? input.anchor.z : -input.anchor.z;
    float2 normal0 = perpendicular(incoming);
    float2 normal1 = perpendicular(outgoing);
    float2 edge0 = signed_radius * normal0;
    float2 edge1 = signed_radius * normal1;
    float2 direction0 = positive ? -incoming : incoming;
    float2 direction1 = positive ? -outgoing : outgoing;
    result.stroke_line0 = float4(edge0, direction0);
    result.stroke_line1 = float4(edge1, direction1);
    float extent = mad(globals.recip_scale, 0.5, input.anchor.z);
    if (input.anchor.w == 2) {
        float2 bevel_direction = normalize(edge0 - edge1);
        result.stroke_line2 = float4(edge0, positive ? bevel_direction : -bevel_direction);
        float a = vid == 1 || vid == 2 ? extent : -globals.recip_scale;
        float b = vid > 1 ? extent : -globals.recip_scale;
        float2 offset = mad(positive ? b : -b, normal1, (positive ? a : -a) * normal0);
        result.position = stroke_position(input.anchor.xy + offset);
        result.stroke_position = offset;
        return result;
    }
    float determinant = dot(perpendicular(direction1), direction0);
    if (abs(determinant) < 0.05) return result;
    float2 bisector_normal = perpendicular(normalize(incoming + outgoing));
    float2 offset;
    if (vid == 0) {
        offset = (positive ? -globals.recip_scale : globals.recip_scale) * bisector_normal;
    } else if (vid == 1) {
        offset = (positive ? extent : -extent) * normal0;
    } else if (vid == 2) {
        float intersection = dot(perpendicular(edge0 - edge1), direction1) / determinant;
        float2 miter = mad(intersection, direction0, edge0);
        offset = mad(positive ? globals.recip_scale : -globals.recip_scale, bisector_normal, miter);
    } else {
        offset = (positive ? extent : -extent) * normal1;
    }
    result.position = stroke_position(input.anchor.xy + offset);
    result.stroke_position = offset;
    return result;
}
