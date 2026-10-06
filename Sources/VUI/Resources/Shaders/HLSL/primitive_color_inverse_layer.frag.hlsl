//
//  File: primitive_color_inverse_layer.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define COLOR_OUTPUT SV_Target2
#define INVERTED_COVERAGE
#define primitive_color primitive_color_inverse_layer
#include "primitive_color.frag.hlsl"
