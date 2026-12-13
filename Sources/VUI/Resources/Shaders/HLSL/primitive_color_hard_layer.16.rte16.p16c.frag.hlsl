//
//  File: primitive_color_hard_layer.16.rte16.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define COLOR_OUTPUT SV_Target2
#define HARD_COVERAGE
#define STROKE_TILE_COORDINATES
#define PRIMITIVE_OUTPUT_TYPE half4
#define primitive_color primitive_color_hard_layer
#include "primitive_color.rte16.p16c.frag.hlsl"
