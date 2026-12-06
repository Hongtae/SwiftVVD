//
//  File: primitive_masked_color_layer_clear_store.rte16.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define COLOR_OUTPUT SV_Target2
#define MASKED_COLOR_CLEAR_STORE
#define primitive_masked_color primitive_masked_color_layer_clear_store
#include "primitive_masked_color.rte16.p16c.frag.hlsl"
