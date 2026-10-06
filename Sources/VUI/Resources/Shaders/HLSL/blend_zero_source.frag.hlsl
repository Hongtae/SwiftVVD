//
//  File: blend_zero_source.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "blend.hlsli"

float4 blend_zero_source(FragmentInput input) : SV_Target0
{
    float4 dst = sampleDestination(input.textureCoordinate);
    if (dst.a != 0.0) dst.rgb /= dst.a;
    // Retain the normal blend's destination normalization, including hidden RGB.
    return float4(dst.rgb * dst.a, dst.a);
}
