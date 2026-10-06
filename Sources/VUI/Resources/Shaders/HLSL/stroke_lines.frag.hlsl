//
//  File: stroke_lines.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "stroke_input.hlsli"

#ifdef STROKE_TASK
#define STROKE_TARGET SV_Target1
#else
#define STROKE_TARGET SV_Target0
#endif

#ifndef STROKE_LINES_ENTRY
#define STROKE_LINES_ENTRY stroke_lines
#endif

float4 STROKE_LINES_ENTRY(float2 position : TEXCOORD0, float2 radius_input : TEXCOORD1,
                    float length_value : TEXCOORD2, float2 caps : TEXCOORD3) : STROKE_TARGET {
    float along = position.x;
    float ratio = along / length_value;
    float t = saturate(ratio);
    float radius = lerp(radius_input.x, radius_input.y, t);
    #ifdef STROKE_SMOOTH
    float effective_radius = max(radius, globals.recip_scale * 0.5);
    half weight = half(radius / effective_radius);
    radius = effective_radius;
    #endif
    float distance_value = abs(position.y);
    if (t != ratio) {
        float outside = abs(min(along, length_value - along));
        bool cap = caps[ratio > 0.5 ? 1 : 0] != 0;
        if (cap && globals.cap_kind == 2) {
            distance_value = max(radius + outside - globals.recip_scale, distance_value);
        } else if (cap && globals.cap_kind == 1) {
            distance_value = max(outside, distance_value);
        } else {
            distance_value = length(float2(outside, distance_value));
        }
    }
    #ifdef STROKE_SMOOTH
    half coverage = half(saturate((globals.recip_scale * 0.5 - (distance_value - radius)) / globals.recip_scale));
    half squared = coverage * coverage;
    half cubic = mad(coverage, half(-2), half(3));
    half result = weight * (squared * cubic);
    #ifdef STROKE_TASK
    return float4(0, result, 0, 0);
    #else
    return float4(result, result, result, result);
    #endif
    #else
    if (!(distance_value - radius < globals.recip_scale * 0.5)) discard;
    #ifdef STROKE_TASK
    return float4(0, 1, 0, 0);
    #else
    return 0;
    #endif
    #endif
}
