//
//  File: apply_mask_half.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "blend.hlsli"
#include "half_rounding.hlsli"

float4 roundMaskColor(float4 color)
{
    return float4(round_to_half_rte(color.r), round_to_half_rte(color.g),
                  round_to_half_rte(color.b), round_to_half_rte(color.a));
}

float4 apply_mask_half(FragmentInput input) : SV_Target0
{
    float4 color = roundMaskColor(sampleSource(input.textureCoordinate));
    float coverage = round_to_half_rte(sampleDestination(input.textureCoordinate).r);
    return roundMaskColor(color * coverage);
}
