//
//  File: path_even_odd_color_task_layer_half.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define EVEN_ODD
#define COLOR_OUTPUT SV_Target2
#define PATH_OUTPUT_TYPE half4
#define path_color_task path_even_odd_color_task_layer_half
#include "path_color_task.frag.hlsl"
