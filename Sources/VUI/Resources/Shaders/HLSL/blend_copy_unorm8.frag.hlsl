//
//  File: blend_copy_unorm8.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "blend_copy.frag.hlsl"

float4 blend_copy_unorm8(FragmentInput input) : SV_Target0
{
    return round(saturate(blend_copy(input)) * 255.0) / 255.0;
}
