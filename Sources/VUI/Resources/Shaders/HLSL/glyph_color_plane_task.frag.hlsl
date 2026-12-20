//
//  File: glyph_color_plane_task.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "half_rounding.hlsli"

#ifndef COLOR_OUTPUT
#define COLOR_OUTPUT SV_Target0
#endif

struct GlyphColorGlobals {
    float4 axes;
    float2 origin;
    float depth;
    uint shape0;
    uint shape1;
    uint color01;
    uint color23;
    uint flags;
};
[[vk::push_constant]] ConstantBuffer<GlyphColorGlobals> globals;
[[vk::input_attachment_index(1)]] [[vk::binding(7, 0)]] SubpassInput<float2> accumulator;

struct GlyphColorOutput {
    float4 color : COLOR_OUTPUT;
    float4 coverage : SV_Target1;
};

GlyphColorOutput glyph_color_plane_task() {
    float2 previous = accumulator.SubpassLoad();
    float clip = globals.flags & 1 ? previous.x : 1;
    float coverage = round_to_half_rte(clip * previous.y);
    float4 color = f16tof32(uint4(globals.color01, globals.color01 >> 16, globals.color23, globals.color23 >> 16));
    GlyphColorOutput result;
    result.color = roundColorHalf(color * coverage);
    if (globals.flags & 2) { result.color = result.color.aaaa; }
    result.coverage = 0;
    return result;
}
