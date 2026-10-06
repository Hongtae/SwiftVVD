//
//  File: draw_image.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "image.hlsli"

float4 draw_image(FragmentInput input) : SV_Target0
{
    float4 sample = f16tof32(f32tof16(sampleImage(input.textureCoordinate)) & 0xffffu);
    float4 color = f16tof32(f32tof16(input.color) & 0xffffu);
    return f16tof32(f32tof16(sample * color) & 0xffffu);
}
