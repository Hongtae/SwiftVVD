//
//  File: layer_spill.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "image.hlsli"

[[vk::input_attachment_index(2)]] [[vk::binding(7, 0)]] SubpassInput<float4> layerInput;

#ifdef SPILL_MASKED
[[vk::input_attachment_index(1)]] [[vk::binding(8, 0)]] SubpassInput<float2> clipInput;
#endif

#ifndef SPILL_OUTPUT_TYPE
#define SPILL_OUTPUT_TYPE float4
#endif

struct Output {
    SPILL_OUTPUT_TYPE color : SV_Target0;
    float4 layer : SV_Target2;
};

Output layer_spill(FragmentInput input) {
    Output output;
#ifdef SPILL_ROUND_LAYER
    float4 layer = SPILL_ROUND_LAYER(layerInput.SubpassLoad());
#else
    float4 layer = f16tof32(f32tof16(layerInput.SubpassLoad()));
#endif
    float4 color = f16tof32(f32tof16(layer * input.color));
#ifdef SPILL_MASKED
    float coverage = f16tof32(f32tof16(clipInput.SubpassLoad().r));
    color = f16tof32(f32tof16(color * coverage));
#endif
    output.color = SPILL_OUTPUT_TYPE(color);
    output.layer = 0.0;
    return output;
}
