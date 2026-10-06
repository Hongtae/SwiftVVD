//
//  File: draw_radial_gradient.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define CURVED_GRADIENT
#include "gradient.hlsli"

float4 draw_radial_gradient(FragmentInput input) : SV_Target0
{
    float t = mad(length(input.textureCoordinate),
        constants.geometry.x, constants.geometry.y);
    return ditherGradient(sampleGradient(t), input);
}
