//
//  File: filter_color_matrix_linear_normalized.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define LINEAR_COLOR
#include "filter_color_matrix_normalized.frag.hlsl"

float4 filter_color_matrix_linear_normalized(FragmentInput input) : SV_Target0
{
    return filter_color_matrix(input);
}
