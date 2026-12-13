//
//  File: primitive_image_unorm8.rte16.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define primitive_image evaluate_image_source
#include "primitive_image.rte16.wout.frag.hlsl"
#undef primitive_image

float4 primitive_image_unorm8(FragmentInput input, float4 position : SV_Position) : SV_Target0
{
    // This pipeline replaces a single UNORM8 texel after the Half coverage product.
    float4 value = float4(evaluate_image_source(input, position));
    return round(saturate(value) * 255.0) / 255.0;
}
