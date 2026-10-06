//
//  File: primitive_masked_color_layer_half.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define COLOR_OUTPUT SV_Target2
#define MASKED_OUTPUT_TYPE half4
#define primitive_masked_color primitive_masked_color_layer_half
#include "primitive_masked_color.frag.hlsl"
