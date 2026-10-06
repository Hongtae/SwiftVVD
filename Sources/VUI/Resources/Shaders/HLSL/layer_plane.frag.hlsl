//
//  File: layer_plane.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "image.hlsli"

float4 layer_plane(FragmentInput input) : SV_Target2 {
    return f16tof32(f32tof16(input.color));
}
