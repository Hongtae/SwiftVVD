//
//  File: task_color_matrix.rte16.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef COLOR_OUTPUT
#define COLOR_OUTPUT SV_Target0
#endif

#ifndef COLOR_ATTACHMENT
#define COLOR_ATTACHMENT 0
#endif

[[vk::input_attachment_index(COLOR_ATTACHMENT)]] [[vk::binding(7, 0)]] SubpassInput<float4> colorInput;
[[vk::binding(0, 0)]] ByteAddressBuffer transferTables;

#include "color_matrix.hlsli"

float4 task_color_matrix() : COLOR_OUTPUT
{
    return evaluateColorMatrix(half4(colorInput.SubpassLoad()));
}
