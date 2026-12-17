//
//  File: layer_spill_blend.rte16.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "image.hlsli"

[[vk::input_attachment_index(2)]] [[vk::binding(7, 0)]] SubpassInput<float4> layerInput;

#define BLEND_ROUND(value) f16tof32(f32tof16(value))
#include "color_blend.hlsli"

[[vk::input_attachment_index(0)]] [[vk::binding(8, 0)]] SubpassInput<float4> colorInput;

#ifdef SPILL_MASKED
[[vk::input_attachment_index(1)]] [[vk::binding(9, 0)]] SubpassInput<float2> clipInput;
#endif

struct Blend {
    uint function;
};
[[vk::push_constant]] ConstantBuffer<Blend> blend;

struct Output {
    float4 color : SV_Target0;
    float4 layer : SV_Target2;
};

// The filtered layer owns its coverage. Apply group opacity before
// composition, then retire the same layer slot as a fixed-function spill.
Output layer_spill_blend(FragmentInput input) {
    Output output;
    float4 source = BLEND_ROUND(BLEND_ROUND(layerInput.SubpassLoad()) * input.color);
    float4 target = BLEND_ROUND(colorInput.SubpassLoad());
    output.color = BLEND_ROUND(compose_color(blend.function, source, target));
#ifdef SPILL_MASKED
    float coverage = BLEND_ROUND(clipInput.SubpassLoad().r);
    output.color = BLEND_ROUND(lerp(target, output.color, coverage));
#endif
    output.layer = 0.0;
    return output;
}
