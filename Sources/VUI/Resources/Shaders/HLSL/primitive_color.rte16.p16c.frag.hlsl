//
//  File: primitive_color.rte16.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef COLOR_OUTPUT
#define COLOR_OUTPUT SV_Target0
#endif

#ifndef PRIMITIVE_OUTPUT_TYPE
#define PRIMITIVE_OUTPUT_TYPE float4
#endif

struct FragmentInput
{
#ifdef RASTER_IMAGE_COORDINATES
    [[vk::location(0)]] noperspective float2 position : TEXCOORD0;
    [[vk::location(1)]] noperspective float4 color : COLOR0;
#else
    [[vk::location(0)]] float2 position : TEXCOORD0;
    [[vk::location(1)]] float4 color : COLOR0;
#endif
#if defined(AFFINE_IMAGE_COORDINATES) || defined(AXIS_CENTER_COVERAGE) || defined(STROKE_COVERAGE) || defined(STROKE_TILE_COORDINATES) || defined(IMAGE_TILE_COORDINATES)
    float4 rasterPosition : SV_Position;
#endif
};

struct Constants
{
    float2 edges;
    float cornerRadius0;
    float cornerRadius1;
    float mixWeight0;
    float mixWeight1;
    float distanceScale;
    uint kind;
    uint mode;
#if defined(HARD_COVERAGE) || defined(STROKE_COVERAGE)
    float strokeRadius;
#endif
#if defined(AXIS_CENTER_COVERAGE) || defined(STROKE_COVERAGE)
    float axisCenterX;
    float axisCenterY;
    float axisScaleU;
    float axisScaleV;
    uint axisSwapped;
#endif
#ifdef STROKE_TILE_COORDINATES
    int2 tileOrigin;
    int2 tileStep;
    int2 tileExponent;
#endif
#ifdef COVERAGE_DEPTH
    float depth;
#endif
#ifdef SEPARATE_COVERAGE_ALPHA
    float shapeAlpha;
#endif
#ifdef COLOR_BLEND_FUNCTION
    uint blendFunction;
#endif
#ifdef IMAGE_PAINT
    float tintR;
    float tintG;
    float tintB;
    float tintA;
    uint imageFlags;
    float shapeAlpha;
    float imageDepth;
    float windowX;
    float windowY;
    float windowWidth;
    float windowHeight;
#ifdef IMAGE_TILE_COORDINATES
    int originU;
    int originV;
    int stepU;
    int stepV;
    int exponentU;
    int exponentV;
#endif
#endif
};
[[vk::push_constant]] ConstantBuffer<Constants> constants;

// Keep each coverage rounding point without requiring a 16-bit shader feature.
#ifdef INTEGER_HALF_ROUNDING
#include "half_rounding.hlsli"
float roundHalf(float x) { return round_to_half_rte(x); }
#else
float roundHalf(float x) { return f16tof32(f32tof16(x)); }
#endif
float cubic(float t) { return roundHalf(roundHalf(t * t) * roundHalf(mad(t, -2.0, 3.0))); }

#include "primitive_distance.hlsli"

#ifdef STROKE_TILE_COORDINATES
#include "primitive_tile_center.hlsli"
#endif

#if defined(COVERAGE_INVERSE) || defined(IMAGE_HARD_HALF_THRESHOLD) || defined(COLOR_HARD_HALF_THRESHOLD)
#include "half_rounding.hlsli"
#endif

PRIMITIVE_OUTPUT_TYPE primitive_color(FragmentInput input) : COLOR_OUTPUT
{
    if (constants.kind == 1) return PRIMITIVE_OUTPUT_TYPE(input.color);
    if (constants.kind == 11)
    {
        float2 footprint = fwidth(input.position);
        float2 lower = max(mad(-footprint, 0.5, input.position), -constants.edges);
        float2 upper = min(mad(footprint, 0.5, input.position), constants.edges);
        float2 overlap = max(upper - lower, 0.0);
        float coverage = roundHalf(saturate((overlap.x * overlap.y) /
                                           (footprint.x * footprint.y)));
        return PRIMITIVE_OUTPUT_TYPE(roundHalf(input.color.r * coverage), roundHalf(input.color.g * coverage),
                                     roundHalf(input.color.b * coverage), roundHalf(input.color.a * coverage));
    }
    float2 position = input.position;
#ifdef STROKE_TILE_COORDINATES
    if (constants.tileStep.x != 0)
    {
        int2 center = (int2(input.rasterPosition.xy) & 31) * 2 + 1;
        int2 value = constants.tileOrigin + constants.tileStep * center;
        position = float2(tileCenter(value.x, constants.tileExponent.x),
                          tileCenter(value.y, constants.tileExponent.y));
    }
#endif
#ifdef AXIS_CENTER_COVERAGE
    float2 delta = input.rasterPosition.xy - float2(constants.axisCenterX, constants.axisCenterY);
    position = (constants.axisSwapped ? delta.yx : delta) * float2(constants.axisScaleU, constants.axisScaleV);
#endif
    float d = primitiveDistance(constants.kind, position, constants.edges,
        float4(constants.cornerRadius0, constants.cornerRadius1,
               constants.mixWeight0, constants.mixWeight1));

#if defined(HARD_COVERAGE) || defined(STROKE_COVERAGE)
#ifdef STROKE_COVERAGE
    if (constants.kind == 2 && constants.axisScaleU != 0.0)
    {
        // Evaluate the two rectangle edges at the pixel center. Interpolating
        // the signed offset can assign opposite signs to coincident corners.
        float2 delta = input.rasterPosition.xy - float2(constants.axisCenterX, constants.axisCenterY);
        precise float2 p = abs((constants.axisSwapped ? delta.yx : delta)
                              * float2(constants.axisScaleU, constants.axisScaleV));
        precise float2 outer = p - (constants.edges + constants.strokeRadius);
        precise float2 inner = (constants.edges - constants.strokeRadius) - p;
        d = max(max(outer.x, outer.y), min(inner.x, inner.y));
    }
    else
#endif
    if (constants.strokeRadius > 0.0) d = abs(d) - constants.strokeRadius;
#endif

    float coverage;
    if (constants.mode == 2)
    {
        // The distance ramp is rounded once before the two Half cubics.
        float t = saturate(roundHalf(mad(-d, constants.distanceScale, 0.5)));
        coverage = cubic(cubic(t));
    }
#if defined(INVERTED_COVERAGE) || defined(HARD_COVERAGE)
    else if (constants.mode == 1)
    {
#if defined(COVERAGE_INVERSE) || defined(IMAGE_HARD_HALF_THRESHOLD) || defined(COLOR_HARD_HALF_THRESHOLD)
        // The hard edge decision uses the rounded Half derivative and
        // threshold. Preserve both conversions in a Float32 shader interface.
        float a = round_to_half_rte(round_to_half_rte(fwidth(d)) * 0.5);
#else
        float a = roundHalf(roundHalf(fwidth(d)) * 0.5);
#endif
        coverage = d < a ? 1.0 : 0.0;
    }
#endif
    else
    {
#ifdef STROKE_COVERAGE
        float width = abs(ddx_fine(d)) + abs(ddy_fine(d));
        float a = roundHalf(roundHalf(width) * 0.5);
#else
        float a = roundHalf(roundHalf(fwidth(d)) * 0.5);
#endif
        // Preserve the signed distance through division. Narrowing its
        // numerator early can move a filtered edge to the next UNORM code.
        float t = saturate(roundHalf((a - d) / roundHalf(a + a)));
        coverage = cubic(t);
#ifdef STROKE_COVERAGE
        // A constant-distance quad has no ramp. The boundary itself is outside.
        if (a == 0.0) coverage = d < 0.0 ? 1.0 : 0.0;
#endif
    }
#ifdef INVERTED_COVERAGE
    coverage = roundHalf(1.0 - coverage);
#endif
    return PRIMITIVE_OUTPUT_TYPE(roundHalf(input.color.r * coverage), roundHalf(input.color.g * coverage),
                                 roundHalf(input.color.b * coverage), roundHalf(input.color.a * coverage));
}
