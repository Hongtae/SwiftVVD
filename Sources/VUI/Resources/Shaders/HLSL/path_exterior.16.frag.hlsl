//
//  File: path_exterior.16.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "path_exterior_coverage.hlsli"

// The output width controls additive blending precision as well as rounding.
half2 path_exterior(float4 position : SV_Position,
                    nointerpolation float2 bounds : TEXCOORD0,
                    nointerpolation float3 input_edge : TEXCOORD1) : SV_Target0 {
    float coverage = path_exterior_coverage(position.xy, bounds, input_edge);
    return half2(0, half(coverage) * half(input_edge.z));
}
