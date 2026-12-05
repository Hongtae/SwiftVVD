//
//  File: layer_plane_clear_store.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "image.hlsli"

[[vk::input_attachment_index(2)]] [[vk::binding(8, 0)]]
SubpassInput<float4> destination;

float4 layer_plane_clear_store(FragmentInput input) : SV_Target2 {
    float4 source = f16tof32(f32tof16(input.color));
    // Source-over on clear can select the final UNORM8 code before blending.
    if (all(destination.SubpassLoad() == 0.0)) {
        source = round(saturate(source) * 255.0) / 255.0;
    }
    return source;
}
