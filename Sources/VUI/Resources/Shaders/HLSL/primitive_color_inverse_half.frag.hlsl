//
//  File: primitive_color_inverse_half.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define INVERTED_COVERAGE
#define PRIMITIVE_OUTPUT_TYPE half4
#define primitive_color primitive_color_inverse_half
#include "primitive_color.frag.hlsl"
