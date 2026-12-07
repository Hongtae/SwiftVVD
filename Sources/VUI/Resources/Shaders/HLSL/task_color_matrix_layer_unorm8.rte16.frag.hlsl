//
//  File: task_color_matrix_layer_unorm8.rte16.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define COLOR_ATTACHMENT 2
#define COLOR_OUTPUT SV_Target2
#define task_color_matrix evaluate_layer_color_matrix
#include "task_color_matrix.rte16.frag.hlsl"
#undef task_color_matrix

float4 task_color_matrix_layer_unorm8() : SV_Target2
{
    // An opaque UNORM8 store can select the final code before attachment conversion.
    float4 value = evaluate_layer_color_matrix();
    return round(saturate(value) * 255.0) / 255.0;
}
