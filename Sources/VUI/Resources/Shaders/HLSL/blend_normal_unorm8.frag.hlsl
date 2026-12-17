//
//  File: blend_normal_unorm8.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "blend_normal.frag.hlsl"
#include "normalized_color_source_over.hlsli"

float4 blend_normal_unorm8(FragmentInput input) : SV_Target0
{
    float4 result = blend_normal(input);
    // Without modulation, preserve the normal blend used by region
    // composition and its transparent-source and backdrop shortcuts.
    if (all(input.color == 1.0)) return result;

    // A modulated color reaches the normalized store as Half.
    // Rounding the Float32 sum to bytes directly can change a tie.
    float4 color = roundColorHalf(result);
    return round(saturate(color) * 255.0) / 255.0;
}
