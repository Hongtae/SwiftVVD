//
//  File: pass_plane_unorm8.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "pass_plane.frag.hlsl"

float4 pass_plane_unorm8() : SV_Target0
{
    return round(saturate(pass_plane()) * 255.0) / 255.0;
}
