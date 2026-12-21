//
//  File: primitive_gradient_task_unorm8.rte16.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "primitive_gradient_task.rte16.p16c.frag.hlsl"

float4 primitive_gradient_task_unorm8(GradientInput input) : SV_Target0
{
    // Quantize only the final replacement, after dithering and coverage.
    return round(saturate(primitive_gradient_task(input)) * 255.0) / 255.0;
}
