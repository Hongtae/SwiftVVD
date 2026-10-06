//
//  File: blend_normal_normalized.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "blend.hlsli"

float4 blend_normal_normalized(FragmentInput input) : SV_Target0
{
    float4 src = sampleSource(input.textureCoordinate) * input.color;
    float4 dst = sampleDestination(input.textureCoordinate);
    // Keep normalized source-over range handling when an intermediate target
    // uses floating storage. The receiving target owns this range decision.
    src = saturate(src);
    return src + dst * (1.0 - src.a);
}
