//
//  File: primitive_ellipse_layer.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define COLOR_OUTPUT SV_Target2
#define INTEGER_HALF_ROUNDING
#define primitive_color ellipse_color_kernel
#include "primitive_color.rte16.p16c.frag.hlsl"

[[vk::input_attachment_index(2)]] [[vk::binding(8, 0)]]
SubpassInput<float4> destination;

float4 primitive_ellipse_layer(FragmentInput input) : SV_Target2
{
    float4 source = ellipse_color_kernel(input);
    // Over a clear layer the source-over result is the source itself.
    if (constants.kind == 5 && constants.mode == 0 && all(destination.SubpassLoad() == 0.0)) {
        source = round(saturate(source) * 255.0) / 255.0;
    }
    return source;
}
