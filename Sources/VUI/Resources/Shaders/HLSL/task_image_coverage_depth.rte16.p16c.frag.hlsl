//
//  File: task_image_coverage_depth.rte16.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define IMAGE_COVERAGE_DEPTH
#include "task_image_coverage.rte16.p16c.frag.hlsl"
struct ImageCoverageDepthOutput
{
    IMAGE_COVERAGE_OUTPUT_TYPE coverage : SV_Target1;
    float depth : SV_Depth;
};
ImageCoverageDepthOutput task_image_coverage_depth(FragmentInput input)
{
    ImageCoverageDepthOutput output;
    output.coverage = taskImageCoverage(input);
    output.depth = (constants.imageDepth + (output.coverage.r < half(0.001) ? 1.0 : 0.0)) * 0x1p-32;
    return output;
}
