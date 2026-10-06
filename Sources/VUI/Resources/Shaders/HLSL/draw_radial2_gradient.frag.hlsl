//
//  File: draw_radial2_gradient.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define RADIAL2_GRADIENT
#include "gradient.hlsli"

#ifndef PRIMITIVE_GRADIENT_OUTPUT_TYPE
#define PRIMITIVE_GRADIENT_OUTPUT_TYPE float4
#endif

PRIMITIVE_GRADIENT_OUTPUT_TYPE draw_radial2_gradient(FragmentInput input) : SV_Target0
{
    float2 coordinate = input.textureCoordinate;
    float offset = constants.geometry.x;
    float ratio = constants.geometry.y;
    bool flipped = constants.geometry.z != 0;
    bool reversed = 1.0 - offset < 0;
    float value;
    bool valid;
    if (ratio > 1.0)
    {
        value = length(coordinate) - coordinate.x / ratio;
        valid = true;
    }
    else if (ratio < 1.0)
    {
        float squared = mad(coordinate.x, coordinate.x, -coordinate.y * coordinate.y);
        float root = sqrt(squared);
        value = ((flipped || reversed) ? -root : root) - coordinate.x / ratio;
        valid = squared >= 0 && value >= 0;
    }
    else
    {
        value = dot(coordinate, coordinate) / coordinate.x;
        valid = value >= 0;
    }
    float t = valid ? halfColor((reversed ? -value : value) + offset) : 0;
    if (valid && flipped) t = halfColor(1.0 - t);
    float4 color = ditherGradient(sampleGradient(t), input);
#ifdef PRIMITIVE_GRADIENT
    float coverage = primitiveGradientCoverage(input);
    return PRIMITIVE_GRADIENT_OUTPUT_TYPE(halfColor(color * coverage));
#else
    return color;
#endif
}
