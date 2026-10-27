//
//  File: primitive_coverage.rte16.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define HARD_COVERAGE
#define primitive_color primitive_coverage_operand
#include "primitive_color.rte16.p16c.frag.hlsl"

#ifndef COVERAGE_OUTPUT_TYPE
#define COVERAGE_OUTPUT_TYPE float2
#endif

COVERAGE_OUTPUT_TYPE primitive_coverage(FragmentInput input) : SV_Target1
{
    float coverage = primitive_coverage_operand(input).r;
#ifdef COVERAGE_INVERSE
    coverage = roundHalf(1.0 - coverage);
#endif
    return COVERAGE_OUTPUT_TYPE(coverage, 0.0);
}
