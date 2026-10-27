//
//  File: image_coverage_mask.16.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define IMAGE_COVERAGE
#include "task_image.hlsli"

half image_coverage_mask(FragmentInput input) : SV_Target0
{
    half alpha = taskImageColor(input).a;
    if (constants.imageFlags & 16u) alpha = half(1) - alpha;
    return half(alpha);
}
