//
//  File: primitive_conic_gradient_raster_unorm8.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "primitive_conic_gradient_raster.frag.hlsl"

float4 primitive_conic_gradient_raster_unorm8(FragmentInput input) : SV_Target0
{
    return round(saturate(primitive_conic_gradient_raster(input)) * 255.0) / 255.0;
}
