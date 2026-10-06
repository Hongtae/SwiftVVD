//
//  File: primitive_radial_gradient.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define PRIMITIVE_GRADIENT
#define CURVED_GRADIENT
#include "gradient.hlsli"

PRIMITIVE_GRADIENT_OUTPUT_TYPE primitive_radial_gradient(FragmentInput input) : SV_Target0
{
    float coverage = primitiveGradientCoverage(input);
    float t = mad(length(input.textureCoordinate), constants.geometry.x, constants.geometry.y);
    float4 color = ditherGradient(sampleGradient(t), input);
    return PRIMITIVE_GRADIENT_OUTPUT_TYPE(halfColor(color * coverage));
}
