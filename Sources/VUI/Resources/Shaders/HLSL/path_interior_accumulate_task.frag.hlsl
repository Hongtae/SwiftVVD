//
//  File: path_interior_accumulate_task.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "half_rounding.hlsli"

[[vk::input_attachment_index(1)]] [[vk::binding(1, 0)]] SubpassInput<float2> accumulator;

// One original interior triangle is submitted per ordered draw.
float4 path_interior_accumulate_task(bool front : SV_IsFrontFace) : SV_Target1 {
    float result = accumulator.SubpassLoad().y + (front ? 1.0 : -1.0);
    return float4(0, round_to_half_rte(result), 0, 0);
}
