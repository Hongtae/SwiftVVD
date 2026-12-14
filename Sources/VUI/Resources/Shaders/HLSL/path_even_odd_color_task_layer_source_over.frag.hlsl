//
//  File: path_even_odd_color_task_layer_source_over.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define EVEN_ODD
#define COLOR_OUTPUT SV_Target2
#define COLOR_INPUT 2
#define path_color_task path_even_odd_color_task_layer_source_over
#include "path_color_task.frag.hlsl"
