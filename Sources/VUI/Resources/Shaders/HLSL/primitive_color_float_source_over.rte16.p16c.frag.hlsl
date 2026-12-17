//
//  File: primitive_color_float_source_over.rte16.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "primitive_color.rte16.p16c.frag.hlsl"
#include "floating_color_source_over.hlsli"

[[vk::input_attachment_index(0)]] [[vk::binding(7, 0)]] SubpassInput<float4> destination;

float4 primitive_color_float_source_over(FragmentInput input) : SV_Target0
{
    return floatingColorSourceOver(primitive_color(input), destination.SubpassLoad());
}
