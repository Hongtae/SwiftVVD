//
//  File: primitive_color_unorm8.rte16.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "primitive_color.rte16.p16c.frag.hlsl"

float4 primitive_color_unorm8(FragmentInput input) : SV_Target0
{
    // A separate source pass stores the covered paint before compositing.
    return round(saturate(primitive_color(input)) * 255.0) / 255.0;
}
