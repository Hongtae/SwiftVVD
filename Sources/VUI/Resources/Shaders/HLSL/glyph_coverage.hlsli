//
//  File: glyph_coverage.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

struct GlyphCoverageGlobals {
    float4 axes;
    float2 origin;
    float depth;
    uint curve0;
    uint curve1;
    uint alpha;
    uint flags;
};
[[vk::push_constant]] ConstantBuffer<GlyphCoverageGlobals> globals;
[[vk::input_attachment_index(1)]] [[vk::binding(7, 0)]] SubpassInput<float2> accumulator;

float2 glyphCoverage(out float depth) {
    float2 previous = accumulator.SubpassLoad();
    float alpha = f16tof32(globals.alpha);
    float value = globals.flags & 1 ? mad(-previous.y, alpha, 1) : previous.y * alpha;
    value = f16tof32(f32tof16(value));
    depth = (globals.depth + (value < f16tof32(0x1419) ? 1 : 0)) * 0x1p-32;
    if (globals.flags & 2) {
        value = f16tof32(f32tof16(value * previous.x));
    }
    return float2(value, 0);
}
