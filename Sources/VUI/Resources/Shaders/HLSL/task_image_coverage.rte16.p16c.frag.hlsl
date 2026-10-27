//
//  File: task_image_coverage.rte16.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define IMAGE_COVERAGE
#define AFFINE_IMAGE_COORDINATES
#include "task_image.hlsli"
#ifndef IMAGE_COVERAGE_OUTPUT_TYPE
#define IMAGE_COVERAGE_OUTPUT_TYPE float2
#endif

IMAGE_COVERAGE_OUTPUT_TYPE taskImageCoverage(FragmentInput input)
{
    half alpha = taskImageColor(input).a;
    if (constants.imageFlags & 16u) alpha = half(1) - alpha;
    return IMAGE_COVERAGE_OUTPUT_TYPE(alpha, 0);
}
#ifndef IMAGE_COVERAGE_DEPTH
IMAGE_COVERAGE_OUTPUT_TYPE task_image_coverage(FragmentInput input) : SV_Target1
{
    return taskImageCoverage(input);
}
#endif
