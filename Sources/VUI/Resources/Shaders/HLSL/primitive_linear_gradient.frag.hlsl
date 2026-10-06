//
//  File: primitive_linear_gradient.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define PRIMITIVE_GRADIENT
#include "gradient.hlsli"

PRIMITIVE_GRADIENT_OUTPUT_TYPE primitive_linear_gradient(FragmentInput input) : SV_Target0
{
    float coverage = primitiveGradientCoverage(input);
    float4 color = ditherGradient(sampleGradient(input.textureCoordinate.x), input);
    return PRIMITIVE_GRADIENT_OUTPUT_TYPE(halfColor(color * coverage));
}
