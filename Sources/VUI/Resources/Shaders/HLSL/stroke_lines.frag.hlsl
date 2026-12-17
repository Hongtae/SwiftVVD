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

#if defined(STROKE_TASK) && !defined(STROKE_SMOOTH)
uint center_index(uint range, uint pixel) {
    uint first = range & 0xffff;
    return clamp(pixel, first, range >> 16) - first;
}

float center_value(uint offset, uint lane) {
    return asfloat(points.Load((offset + lane) * 4));
}
#endif

float4 STROKE_LINES_ENTRY(
#if defined(STROKE_TASK) && !defined(STROKE_SMOOTH)
    float4 screen : SV_Position,
    [[vk::location(4)]] nointerpolation uint4 raster : TEXCOORD4,
#endif
    [[vk::location(0)]] float2 position : TEXCOORD0,
    [[vk::location(1)]] float2 radius_input : TEXCOORD1,
    [[vk::location(2)]] float length_value : TEXCOORD2,
    [[vk::location(3)]] float2 caps : TEXCOORD3) : STROKE_TARGET {
#if defined(STROKE_TASK) && !defined(STROKE_SMOOTH)
    if (raster.x != 0) {
        uint2 pixel = (raster.x >> 31) != 0 ? uint2(screen.yx) : uint2(screen.xy);
        bool hasDirection = (raster.x & STROKE_DIRECTION) != 0;
        uint start = (raster.x & STROKE_WORD_MASK) + (hasDirection ? 2u : 0u);
        uint count = raster.y - start;
        uint span = (raster.z >> 16) - (raster.z & 0xffff) + 1;
        uint lane = center_index(raster.z, pixel.x);
        // Long straight runs store just the two ends. The middle has
        // constant radius and is entirely between the two cap planes.
        if (span == count || lane < count / 2) {
            position.x = center_value(start, lane);
        } else if (lane >= span - count / 2) {
            position.x = center_value(start, lane - (span - count));
        }
        bool grid = (raster.w & STROKE_GRID) != 0;
        uint row = center_index(raster.w & ~STROKE_GRID, pixel.y);
        position.y = center_value(raster.y, grid ? row * span + lane : row);
    }
#endif
    float along = position.x;
    float ratio = along / length_value;
    float t = saturate(ratio);
    // A constant-width segment must keep its radius exactly, even at a
    // fractional distance where two weighted terms would round separately.
    float radius = mad(t, radius_input.y - radius_input.x, radius_input.x);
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
