//
//  File: image_mask_coverage.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "image.hlsli"

struct Constants
{
    float4 clampBounds;
    uint inverse;
#ifdef COVERAGE_DEPTH
    float depth;
#endif
};
[[vk::push_constant]] ConstantBuffer<Constants> constants;

#ifndef MASK_OUTPUT_TYPE
#define MASK_OUTPUT_TYPE float2
#endif

MASK_OUTPUT_TYPE image_mask_coverage(FragmentInput input) : SV_Target1
{
    float2 uv = clamp(input.textureCoordinate, constants.clampBounds.xy, constants.clampBounds.zw);
    float sample = f16tof32(f32tof16(sampleImage(uv).r));
    float alpha = f16tof32(f32tof16(input.color.a));
    float coverage = f16tof32(f32tof16(sample * alpha));
    if (constants.inverse != 0) coverage = f16tof32(f32tof16(1.0 - coverage));
    return MASK_OUTPUT_TYPE(coverage, 0.0);
}
