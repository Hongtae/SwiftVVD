//
//  File: task_image_unorm8.rte16.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "task_image.rte16.p16c.frag.hlsl"

float4 task_image_unorm8(FragmentInput input) : SV_Target0
{
    return round(saturate(task_image(input)) * 255.0) / 255.0;
}
