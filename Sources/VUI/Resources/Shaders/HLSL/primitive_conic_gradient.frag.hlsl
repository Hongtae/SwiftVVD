//
//  File: primitive_conic_gradient.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define PRIMITIVE_GRADIENT
#define CURVED_GRADIENT
#define CONIC_GRADIENT
#include "gradient.hlsli"
#ifdef CONIC_RASTER_COORDINATES
#include "gradient_raster_coordinates.hlsli"
#endif

PRIMITIVE_GRADIENT_OUTPUT_TYPE primitive_conic_gradient(FragmentInput input) : SV_Target0
{
    float coverage = primitiveGradientCoverage(input);
#ifdef CONIC_RASTER_COORDINATES
    float2 coordinate = gradientRasterCoordinate(input.position.xy, input.textureCoordinate);
#else
    float2 coordinate = conicCoordinate(input);
#endif
    float signedY = asfloat((asuint(coordinate.x) & 0x80000000) | (asuint(coordinate.y) & 0x7fffffff));
    float ratio = (coordinate.x - signedY) / max(0.0001, abs(coordinate.x) + abs(coordinate.y));
    float square = ratio * ratio;
    float value = mad(square, -0.012341007590293884, 0.08661587536334991);
    value = mad(value, square, -0.282274454832077);
    value = mad(value, square, 0.9929561018943787);
    float angle = mad(value, ratio, coordinate.x < 0 ? -2.356194496154785 : -0.7853981852531433);
    if (!(coordinate.y < 0)) angle = -angle;
    if (angle < constants.geometry.y) angle += 6.2831854820251465;
    float t = saturate(mad(angle, 0.15915493667125702, constants.geometry.x));
    float4 color = ditherGradient(sampleGradient(t), input);
    return PRIMITIVE_GRADIENT_OUTPUT_TYPE(halfColor(color * coverage));
}
