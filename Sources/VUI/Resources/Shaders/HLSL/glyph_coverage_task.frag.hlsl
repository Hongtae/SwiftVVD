//
//  File: glyph_coverage_task.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "glyph_coverage.hlsli"

float4 glyph_coverage_task() : SV_Target1 {
    float depth;
    return float4(glyphCoverage(depth), 0, 0);
}
