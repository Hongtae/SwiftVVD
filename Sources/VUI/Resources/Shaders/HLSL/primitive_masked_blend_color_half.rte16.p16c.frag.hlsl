//
//  File: primitive_masked_blend_color_half.rte16.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define COLOR_BLEND_HALF
#define COLOR_BLEND_MASKED
#define primitive_blend_color primitive_masked_blend_color_half
#include "primitive_blend_color.rte16.p16c.frag.hlsl"
