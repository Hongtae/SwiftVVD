//
//  File: primitive_masked_scalar_color.rte16.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define primitive_masked_color primitive_masked_scalar_shape
#include "primitive_masked_color.rte16.p16c.frag.hlsl"

#ifndef SCALAR_OUTPUT_TYPE
#define SCALAR_OUTPUT_TYPE float4
#endif

SCALAR_OUTPUT_TYPE primitive_masked_scalar_color(FragmentInput input) : SV_Target0
{
    float alpha = primitive_masked_scalar_shape(input).a;
    return SCALAR_OUTPUT_TYPE(alpha, alpha, alpha, alpha);
}
