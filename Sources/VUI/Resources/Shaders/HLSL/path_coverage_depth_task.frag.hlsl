//
//  File: path_coverage_depth_task.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "path_coverage.hlsli"

struct PathCoverageOutput {
    float4 coverage : SV_Target1;
    float depth : SV_Depth;
};

PathCoverageOutput path_coverage_depth_task() {
    PathCoverageOutput output;
    output.coverage = float4(pathCoverage(output.depth), 0, 0);
    return output;
}
