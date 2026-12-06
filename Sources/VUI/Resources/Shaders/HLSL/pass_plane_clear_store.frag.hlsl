//
//  File: pass_plane_clear_store.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "pass_plane.frag.hlsl"

[[vk::input_attachment_index(0)]] [[vk::binding(7, 0)]]
SubpassInput<float4> destination;

float4 pass_plane_clear_store() : SV_Target0 {
    float4 source = pass_plane();
    // Source-over on clear can select the final UNORM8 code before blending.
    if (all(destination.SubpassLoad() == 0.0)) {
        source = round(saturate(source) * 255.0) / 255.0;
    }
    return source;
}
