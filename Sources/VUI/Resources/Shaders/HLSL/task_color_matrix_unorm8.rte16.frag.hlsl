//
//  File: task_color_matrix_unorm8.rte16.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define task_color_matrix evaluate_color_matrix
#include "task_color_matrix.rte16.frag.hlsl"
#undef task_color_matrix

float4 task_color_matrix_unorm8() : SV_Target0
{
    // An opaque UNORM8 store can select the final code before attachment conversion.
    float4 value = evaluate_color_matrix();
    return round(saturate(value) * 255.0) / 255.0;
}
