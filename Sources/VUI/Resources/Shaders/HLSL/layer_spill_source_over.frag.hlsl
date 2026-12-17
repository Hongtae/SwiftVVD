//
//  File: layer_spill_source_over.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "normalized_color_source_over.hlsli"

// Round the stored layer before applying opacity. Rounding the result
// alone can change which byte is written by the subsequent blend.
#define SPILL_ROUND_LAYER roundColorHalf
#include "layer_spill.frag.hlsl"

[[vk::input_attachment_index(0)]] [[vk::binding(8, 0)]] SubpassInput<float4> colorInput;

Output layer_spill_source_over(FragmentInput input)
{
    // The opacity is applied to the accumulated layer before source-over.
    // The spill also clears the layer for the next group.
    Output output = layer_spill(input);
    output.color = normalizedColorSourceOver(output.color, colorInput.SubpassLoad());
    return output;
}
