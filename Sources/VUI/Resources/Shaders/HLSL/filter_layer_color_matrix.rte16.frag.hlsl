//
//  File: filter_layer_color_matrix.rte16.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "image.hlsli"

struct ColorInfo { uint extendedRange; };
[[vk::binding(1, 0)]] ConstantBuffer<ColorInfo> frameColorInfo;
[[vk::binding(0, 1)]] ByteAddressBuffer transferTables;

#include "color_matrix.hlsli"

float4 filter_layer_color_matrix(FragmentInput input) : SV_Target0
{
    float4 value = sampleImage(input.textureCoordinate) * input.color;
    // The working texture can use floating storage even when the layer
    // has normalized input and output. Preserve both store boundaries.
    bool normalized = frameColorInfo.extendedRange == 0;
    if (normalized) value = round(saturate(value) * 255.0) / 255.0;
    value = evaluateColorMatrix(half4(value));
    if (normalized) value = round(saturate(value) * 255.0) / 255.0;
    return value;
}
