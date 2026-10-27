//
//  File: path_exterior_accumulate.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "half_rounding.hlsli"
#include "path_exterior_coverage.hlsli"

#ifndef PATH_ACCUMULATOR_ATTACHMENT
#define PATH_ACCUMULATOR_ATTACHMENT 0
#endif
[[vk::input_attachment_index(PATH_ACCUMULATOR_ATTACHMENT)]]
[[vk::binding(1, 0)]] SubpassInput<float2> accumulator;

// Each draw covers one original edge quad. Attachment receiving orders draws;
// the explicit sum avoids fixed blending's different output-width precision.
float4 path_exterior_accumulate(float4 position : SV_Position,
                               nointerpolation float2 bounds : TEXCOORD0,
                               nointerpolation float3 input_edge : TEXCOORD1) : SV_Target0 {
    float coverage = path_exterior_coverage(position.xy, bounds, input_edge);
    float result = accumulator.SubpassLoad().y + coverage * input_edge.z;
    return float4(0, round_to_half_rte(result), 0, 0);
}
