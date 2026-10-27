//
//  File: primitive_coverage_depth.rte16.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define COVERAGE_DEPTH
#define primitive_coverage primitive_coverage_depth_operand
#include "primitive_coverage.rte16.p16c.frag.hlsl"

struct CoverageDepthOutput
{
    COVERAGE_OUTPUT_TYPE coverage : SV_Target1;
    float depth : SV_Depth;
};

CoverageDepthOutput primitive_coverage_depth(FragmentInput input)
{
    COVERAGE_OUTPUT_TYPE value = primitive_coverage_depth_operand(input);
    CoverageDepthOutput output;
    output.coverage = value;
    output.depth = (constants.depth + (value.r < f16tof32(f32tof16(0.001)) ? 1.0 : 0.0)) * 0x1p-32;
    return output;
}
