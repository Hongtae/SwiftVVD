//
//  File: layer_image_source_over.rte16.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "layer_image.rte16.p16c.frag.hlsl"
#include "normalized_color_source_over.hlsli"

[[vk::input_attachment_index(0)]] [[vk::binding(7, 0)]] SubpassInput<float4> destination;

float4 layer_image_source_over(FragmentInput input, float4 position : SV_Position) : SV_Target0
{
    float4 source = layer_image(input, position);
    return normalizedColorSourceOver(source, destination.SubpassLoad());
}
