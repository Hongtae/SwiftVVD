//
//  File: pass_plane_source_over.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "pass_plane.frag.hlsl"
#include "normalized_color_source_over.hlsli"

[[vk::input_attachment_index(0)]] [[vk::binding(7, 0)]] SubpassInput<float4> colorInput;

float4 pass_plane_source_over() : SV_Target0
{
    return normalizedColorSourceOver(pass_plane(), colorInput.SubpassLoad());
}
