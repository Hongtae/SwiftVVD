//
//  File: path_image_task_layer_source_over.rte16.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define COLOR_OUTPUT SV_Target2
#define path_image_task evaluate_image_layer
#include "path_image_task.rte16.frag.hlsl"
#include "normalized_color_source_over.hlsli"

[[vk::input_attachment_index(2)]] [[vk::binding(8, 0)]] SubpassInput<float4> layerInput;

ImageOutput path_image_task_layer_source_over(ImageInput input)
{
    ImageOutput result = evaluate_image_layer(input);
    result.color = normalizedColorSourceOver(result.color, layerInput.SubpassLoad());
    return result;
}
