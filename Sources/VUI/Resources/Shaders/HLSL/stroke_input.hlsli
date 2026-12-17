//
//  File: stroke_input.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "raster_grid.hlsli"

// For line tasks, word offsets and pixel ranges share their high
// bits with the vertical-axis, direction and transverse-grid flags.
#define STROKE_WORD_MASK 0x3fffffffu
#define STROKE_DIRECTION 0x40000000u
#define STROKE_GRID 0x80000000u

struct StrokeGlobals {
    float2 view_matrix0;
    float2 view_matrix1;
    float2 view_matrix2;
#ifdef STROKE_TASK
    float2 source_offset;
    float depth;
    float texture_scale;
#endif
    float recip_scale;
    uint cap_kind;
    float2 viewport_size;
    float2 viewport_origin;
#ifdef STROKE_TASK
    uint raster_offset;
#endif
};
[[vk::push_constant]] ConstantBuffer<StrokeGlobals> globals;

struct StrokeInput {
    [[vk::location(0)]] float4 previous : POSITION0;
    [[vk::location(1)]] float4 anchor : POSITION1;
    [[vk::location(2)]] float4 next : POSITION2;
    [[vk::location(3)]] float4 following : POSITION3;
};

#ifdef STROKE_TASK
[[vk::binding(0, 0)]] ByteAddressBuffer points;
float4 stroke_point(uint index) {
    uint4 value = points.Load4(index * 16);
    return float4(asfloat(value.xyz), int(value.w) >> 16);
}
#endif

float2 perpendicular(float2 direction) { return float2(-direction.y, direction.x); }
float4 stroke_position(float2 coordinate) {
    float2 q = mad(coordinate.x, globals.view_matrix0,
                   mad(coordinate.y, globals.view_matrix1, globals.view_matrix2));
    float2 pixel = raster_grid_pixel(q, globals.viewport_size, globals.viewport_origin);
    q = raster_grid_position(pixel, globals.viewport_size, globals.viewport_origin);
#ifdef STROKE_TASK
    return float4(q, globals.depth * 2.3283064365386963e-10, 1);
#else
    return float4(q, 0, 1);
#endif
}
