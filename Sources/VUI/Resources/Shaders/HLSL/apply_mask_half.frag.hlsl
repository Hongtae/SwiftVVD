//
//  File: apply_mask_half.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "blend.hlsli"

float4 apply_mask_half(FragmentInput input) : SV_Target0
{
    float4 color = f16tof32(f32tof16(sampleSource(input.textureCoordinate)) & 0xffffu);
    float coverage = f16tof32(f32tof16(sampleDestination(input.textureCoordinate).r) & 0xffffu);
    return f16tof32(f32tof16(color * coverage) & 0xffffu);
}
