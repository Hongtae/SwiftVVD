//
//  File: plane_scalar_color.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef SCALAR_OUTPUT_TYPE
#define SCALAR_OUTPUT_TYPE float4
#endif

struct FragmentInput
{
    [[vk::location(1)]] float4 color : COLOR0;
};

SCALAR_OUTPUT_TYPE plane_scalar_color(FragmentInput input) : SV_Target0
{
    return SCALAR_OUTPUT_TYPE(input.color.aaaa);
}
