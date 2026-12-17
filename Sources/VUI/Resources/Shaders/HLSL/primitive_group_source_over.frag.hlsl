//
//  File: primitive_group_source_over.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "primitive_group.frag.hlsl"
#include "normalized_color_source_over.hlsli"

[[vk::input_attachment_index(0)]] [[vk::binding(7, 0)]] SubpassInput<float4> destination;

float4 primitive_group_source_over(FragmentInput input, float4 position : SV_Position) : SV_Target0
{
    return normalizedColorSourceOver(primitive_group(input, position), destination.SubpassLoad());
}
