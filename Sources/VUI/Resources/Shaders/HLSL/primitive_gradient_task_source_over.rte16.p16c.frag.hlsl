//
//  File: primitive_gradient_task_source_over.rte16.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "primitive_gradient_task.rte16.p16c.frag.hlsl"
#include "normalized_color_source_over.hlsli"

[[vk::input_attachment_index(0)]] [[vk::binding(8, 0)]] SubpassInput<float4> destination;

float4 primitive_gradient_task_source_over(GradientInput input) : SV_Target0
{
    return normalizedColorSourceOver(primitive_gradient_task(input), destination.SubpassLoad());
}
