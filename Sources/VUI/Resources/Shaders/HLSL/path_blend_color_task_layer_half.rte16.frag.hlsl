//
//  File: path_blend_color_task_layer_half.rte16.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define COLOR_BLEND_HALF
#define COLOR_OUTPUT SV_Target2
#define COLOR_INPUT 2
// Attachment input and output use the same portable Float representation;
// the blend arithmetic still rounds each intermediate to Half.
#define path_blend_color_task path_blend_color_task_layer_half
#include "path_blend_color_task.frag.hlsl"
