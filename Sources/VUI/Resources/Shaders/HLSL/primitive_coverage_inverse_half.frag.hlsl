//
//  File: primitive_coverage_inverse_half.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define COVERAGE_OUTPUT_TYPE half2
#define COVERAGE_INVERSE
#define primitive_coverage primitive_coverage_inverse_half
#include "primitive_coverage.frag.hlsl"
