//
//  File: primitive_radial2_gradient_unorm8.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "primitive_radial2_gradient.frag.hlsl"

float4 primitive_radial2_gradient_unorm8(FragmentInput input) : SV_Target0
{
    return round(saturate(primitive_radial2_gradient(input)) * 255.0) / 255.0;
}
