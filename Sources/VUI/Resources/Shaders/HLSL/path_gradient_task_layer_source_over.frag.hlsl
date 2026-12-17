//
//  File: path_gradient_task_layer_source_over.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define COLOR_OUTPUT SV_Target2
#define path_gradient_task evaluate_gradient_layer
#include "path_gradient_task.frag.hlsl"
#include "normalized_color_source_over.hlsli"

[[vk::input_attachment_index(2)]] [[vk::binding(8, 0)]] SubpassInput<float4> layerInput;

GradientOutput path_gradient_task_layer_source_over(GradientInput input)
{
    GradientOutput result = evaluate_gradient_layer(input);
    result.color = normalizedColorSourceOver(result.color, layerInput.SubpassLoad());
    return result;
}
