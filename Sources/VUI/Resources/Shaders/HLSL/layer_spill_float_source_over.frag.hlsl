//
//  File: layer_spill_float_source_over.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "floating_color_source_over.hlsli"

#define SPILL_ROUND_LAYER roundColorHalf
#include "layer_spill.frag.hlsl"

[[vk::input_attachment_index(0)]] [[vk::binding(8, 0)]] SubpassInput<float4> colorInput;

Output layer_spill_float_source_over(FragmentInput input)
{
    Output output = layer_spill(input);
    output.color = floatingColorSourceOver(output.color, colorInput.SubpassLoad());
    return output;
}
