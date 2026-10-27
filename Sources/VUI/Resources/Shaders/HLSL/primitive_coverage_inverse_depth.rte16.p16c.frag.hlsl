//
//  File: primitive_coverage_inverse_depth.rte16.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define COVERAGE_INVERSE
#define primitive_coverage_depth primitive_coverage_inverse_depth
#include "primitive_coverage_depth.rte16.p16c.frag.hlsl"
