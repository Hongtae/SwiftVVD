//
//  File: glyph_mask_task.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "half_rounding.hlsli"

[[vk::binding(1, 0)]] ByteAddressBuffer bitmap;

float2 glyph_mask_task(noperspective float offset : TEXCOORD0,
                       noperspective float size : TEXCOORD1,
                       noperspective float position : TEXCOORD2) : SV_Target1 {
    float index = floor(position);
    float coverage = 0;
    if (index >= 0 && index < size) {
        uint address = uint(int(offset) + int(index));
        uint byteValue = (bitmap.Load(address & ~3u) >> ((address & 3u) * 8)) & 255;
        coverage = round_to_half_rte(float(byteValue) * f16tof32(0x1c04));
    }
    return float2(0, coverage);
}
