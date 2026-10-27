//
//  File: image_mask_filtered_coverage.rte16.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define layer_image_filtered filteredMaskColor
#include "layer_image_filtered.rte16.p16c.frag.hlsl"

#ifndef MASK_OUTPUT_TYPE
#define MASK_OUTPUT_TYPE float2
#endif

MASK_OUTPUT_TYPE image_mask_filtered_coverage(FragmentInput input, float4 position : SV_Position) : SV_Target1
{
    half coverage = half(filteredMaskColor(input, position).a);
    if ((constants.channels & 8u) != 0u) coverage = half(1) - coverage;
    return MASK_OUTPUT_TYPE(coverage, 0);
}
