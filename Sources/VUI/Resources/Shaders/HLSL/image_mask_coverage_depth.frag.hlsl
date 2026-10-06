//
//  File: image_mask_coverage_depth.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define COVERAGE_DEPTH
#define image_mask_coverage image_mask_coverage_depth_operand
#include "image_mask_coverage.frag.hlsl"

struct CoverageDepthOutput
{
    MASK_OUTPUT_TYPE coverage : SV_Target1;
    float depth : SV_Depth;
};

CoverageDepthOutput image_mask_coverage_depth(FragmentInput input)
{
    MASK_OUTPUT_TYPE value = image_mask_coverage_depth_operand(input);
    CoverageDepthOutput output;
    output.coverage = value;
    output.depth = (constants.depth + (value.r < f16tof32(f32tof16(0.001)) ? 1.0 : 0.0)) * 0x1p-32;
    return output;
}
