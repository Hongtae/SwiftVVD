//
//  File: glyph_coverage_depth_task.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "glyph_coverage.hlsli"

struct GlyphCoverageOutput {
    float4 coverage : SV_Target1;
    float depth : SV_Depth;
};

GlyphCoverageOutput glyph_coverage_depth_task() {
    GlyphCoverageOutput result;
    result.coverage = float4(glyphCoverage(result.depth), 0, 0);
    return result;
}
