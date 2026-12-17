//
//  File: apply_mask_unorm8.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "blend.hlsli"

float4 apply_mask_unorm8(FragmentInput input) : SV_Target0
{
    float4 color = sampleSource(input.textureCoordinate);
    float coverage = sampleDestination(input.textureCoordinate).r;
    // Preserve the full mask value until the single normalized store.
    return round(saturate(color * coverage) * 255.0) / 255.0;
}
