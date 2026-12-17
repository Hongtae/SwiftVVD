//
//  File: stroke_joins.frag.hlsl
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

#ifndef STROKE_JOINS_ENTRY
#define STROKE_JOINS_ENTRY stroke_joins
#endif

float4 STROKE_JOINS_ENTRY(float4 line0 : TEXCOORD0, float4 line1 : TEXCOORD1,
                    float2 position : TEXCOORD2, float4 line2 : TEXCOORD3,
                    float join : TEXCOORD4
#if defined(STROKE_TASK) && !defined(STROKE_SMOOTH)
                    , nointerpolation float2 anchor : TEXCOORD5, float4 screen : SV_Position
#endif
                    ) : STROKE_TARGET {
#if defined(STROKE_TASK) && !defined(STROKE_SMOOTH)
    // Hard axis tables are installed only in the identity pixel basis.
    // Evaluate the bevel at the same center as its two adjoining edges.
    if (globals.raster_offset != 0 && join == 2 &&
        (line0.z == 0 || line0.w == 0) && (line1.z == 0 || line1.w == 0)) {
        position = screen.xy - anchor;
    }
#endif
    float d0 = dot(perpendicular(line0.zw), line0.xy - position);
    float d1 = dot(perpendicular(line1.zw), line1.xy - position);
    float distance_value = max(d0, d1);
    if (join == 2 || join == -2) {
        float d2 = dot(perpendicular(line2.zw), line2.xy - position);
        distance_value = max(distance_value, d2);
    }
    #ifdef STROKE_SMOOTH
    half coverage = half(saturate((globals.recip_scale * 0.5 - distance_value) / globals.recip_scale));
    half squared = coverage * coverage;
    half cubic = mad(coverage, half(-2), half(3));
    half result = squared * cubic;
    #ifdef STROKE_TASK
    return float4(0, result, 0, 0);
    #else
    return float4(result, result, result, result);
    #endif
    #else
    if (!(distance_value < globals.recip_scale * 0.5)) discard;
    #ifdef STROKE_TASK
    return float4(0, 1, 0, 0);
    #else
    return 0;
    #endif
    #endif
}
