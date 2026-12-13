//
//  File: task_image_layer_clear_store.rte16.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define COLOR_OUTPUT SV_Target2
#define RASTER_IMAGE_COORDINATES
#define AFFINE_IMAGE_COORDINATES
#include "task_image.hlsli"

[[vk::input_attachment_index(2)]] [[vk::binding(8, 0)]] SubpassInput<float4> destination;

float4 task_image_layer_clear_store(FragmentInput input) : SV_Target2
{
    float4 source = float4(taskImageColor(input));
    // Source-over on a clear layer stores the source unchanged. Populated
    // pixels still need the original source, including its unrounded alpha.
    if (all(destination.SubpassLoad() == 0.0))
        return round(saturate(source) * 255.0) / 255.0;
    return source;
}
