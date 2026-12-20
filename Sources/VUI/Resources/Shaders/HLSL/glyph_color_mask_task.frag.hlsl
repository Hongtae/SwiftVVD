//
//  File: glyph_color_mask_task.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

// Keep mask, clip and color products at separate binary16 boundaries.
// A pack immediately followed by an unpack can lose the rounding step.
#include "half_rounding.hlsli"

#ifndef COLOR_OUTPUT
#define COLOR_OUTPUT SV_Target0
#endif

struct GlyphColorGlobals {
    float4 axes;
    float2 origin;
    float depth;
    uint color01;
    uint color23;
    uint flags;
};
[[vk::push_constant]] ConstantBuffer<GlyphColorGlobals> globals;
[[vk::binding(1, 0)]] ByteAddressBuffer bitmap;
[[vk::input_attachment_index(1)]] [[vk::binding(7, 0)]] SubpassInput<float2> accumulator;

float4 glyph_color_mask_task(noperspective float offset : TEXCOORD0,
                             noperspective float size : TEXCOORD1,
                             noperspective float position : TEXCOORD2) : COLOR_OUTPUT {
    float index = floor(position);
    float glyph = 0;
    if (index >= 0 && index < size) {
        uint address = uint(int(offset) + int(index));
        uint byteValue = (bitmap.Load(address & ~3u) >> ((address & 3u) * 8)) & 255;
        glyph = round_to_half_rte(float(byteValue) * f16tof32(0x1c04));
    }
    float clip = globals.flags & 1 ? accumulator.SubpassLoad().x : 1;
    float coverage = round_to_half_rte(clip * glyph);
    float4 color = f16tof32(uint4(globals.color01, globals.color01 >> 16, globals.color23, globals.color23 >> 16));
    float4 result = roundColorHalf(color * coverage);
    return globals.flags & 2 ? result.aaaa : result;
}
