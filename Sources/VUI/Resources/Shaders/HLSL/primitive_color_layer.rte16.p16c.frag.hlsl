//
//  File: primitive_color_layer.rte16.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

// The Float layer interface needs the same explicit rounding of
// signed distance and coverage as the Float color attachment.
#define EXACT_DISTANCE_ROUNDING
#define COLOR_OUTPUT SV_Target2
#define primitive_color primitive_color_layer
#include "primitive_color.rte16.p16c.frag.hlsl"
