//
//  File: solid_color_unorm8.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "solid_color.frag.hlsl"

float4 solid_color_unorm8(FragmentInput input) : SV_Target0
{
    return round(saturate(solid_color(input)) * 255.0) / 255.0;
}
