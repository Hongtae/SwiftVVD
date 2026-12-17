//
//  File: primitive_masked_color_source_over.rte16.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

// Match the distance ramp of the unmasked solid before applying the clip.
#define EXACT_DISTANCE_ROUNDING
#define MASKED_COLOR_SOURCE_OVER
#define primitive_masked_color primitive_masked_color_source_over
#include "primitive_masked_color.rte16.p16c.frag.hlsl"
