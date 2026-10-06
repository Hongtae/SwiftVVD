//
//  File: path_exterior.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

// The output width controls additive blending precision as well as rounding.
half2 path_exterior(float4 position : SV_Position,
                    nointerpolation float2 bounds : TEXCOORD0,
                    nointerpolation float3 input_edge : TEXCOORD1) : SV_Target0 {
    float2 pixel = float2(int2(position.xy));
    float y0 = max(pixel.y, bounds.x);
    float y1 = min(pixel.y + 1, bounds.y);
    float2 edge = mad(float2(y0, y1), input_edge.x, input_edge.y - pixel.x);
    if (input_edge.x < 0) edge = edge.yx;
    float2 clipped = saturate(edge);
    float difference = edge.y - edge.x;
    float height = saturate(y1 - y0);
    float coverage = mad(clipped.y, -height, height);
    if (difference != 0) {
        float center = mad(clipped.y, 0.5, -edge.x);
        center = mad(clipped.x, 0.5, center);
        float area = (height / difference) * center;
        coverage = mad(-clipped.x, area, coverage);
        coverage = mad(clipped.y, area, coverage);
    }
    return half2(0, half(coverage) * half(input_edge.z));
}
