//
//  File: path_even_odd_color_task_layer.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define COLOR_OUTPUT SV_Target2
#define COLOR_INPUT 2
#define EVEN_ODD
#define path_color_task path_even_odd_color_task_layer
#include "path_color_task.frag.hlsl"
