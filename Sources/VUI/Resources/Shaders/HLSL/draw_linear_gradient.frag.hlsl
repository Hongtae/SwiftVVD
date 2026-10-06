//
//  File: draw_linear_gradient.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "gradient.hlsli"

float4 draw_linear_gradient(FragmentInput input) : SV_Target0
{
    return ditherGradient(sampleGradient(input.textureCoordinate.x), input);
}
