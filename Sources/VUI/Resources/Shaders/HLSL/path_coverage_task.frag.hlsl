//
//  File: path_coverage_task.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "path_coverage.hlsli"

float4 path_coverage_task() : SV_Target1 {
    float depth;
    return float4(pathCoverage(depth), 0, 0);
}
