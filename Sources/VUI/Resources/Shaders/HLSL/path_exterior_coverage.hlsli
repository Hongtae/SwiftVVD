//
//  File: path_exterior_coverage.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "float32_fma.hlsli"

float path_exterior_coverage(float2 position, float2 bounds, float3 input_edge) {
    float2 pixel = float2(int2(position));
    float y0 = max(pixel.y, bounds.x);
    float y1 = min(pixel.y + 1, bounds.y);
    float offset = input_edge.y - pixel.x;
    float2 edge = float2(fused_multiply_add(y0, input_edge.x, offset),
                         fused_multiply_add(y1, input_edge.x, offset));
    if (input_edge.x < 0) edge = edge.yx;
    float2 clipped = saturate(edge);
    float difference = edge.y - edge.x;
    float height = saturate(y1 - y0);
    float coverage = fused_multiply_add(clipped.y, -height, height);
    if (difference != 0) {
        float center = fused_multiply_add(clipped.y, 0.5, -edge.x);
        center = fused_multiply_add(clipped.x, 0.5, center);
        float area = (height / difference) * center;
        coverage = fused_multiply_add(-clipped.x, area, coverage);
        coverage = fused_multiply_add(clipped.y, area, coverage);
    }
    return coverage;
}
