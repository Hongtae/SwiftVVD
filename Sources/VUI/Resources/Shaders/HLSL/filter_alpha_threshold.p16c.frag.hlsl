//
//  File: filter_alpha_threshold.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "image.hlsli"

struct Constants {
    float4 color;
    float scale;
    float bias;
    uint unbounded;
    uint normalized;
};

[[vk::push_constant]] ConstantBuffer<Constants> constants;

struct ColorInfo {
    uint extendedRange;
};

[[vk::binding(1, 0)]] ConstantBuffer<ColorInfo> frameColorInfo;

float halfValue(float x) {
    return f16tof32(f32tof16(x) & 0xffffu);
}

float4 filter_alpha_threshold(FragmentInput input) : SV_Target0
{
    float alpha = sampleImage(input.textureCoordinate).a;
    if (constants.normalized != 0 && frameColorInfo.extendedRange == 0)
        alpha = round(saturate(alpha) * 255.0) / 255.0;
    alpha = halfValue(alpha);
    float value = halfValue(mad(alpha, constants.scale, constants.bias));
    float width = max(halfValue(fwidth(value)), f16tof32(0x1419));
    float reciprocal = halfValue(1.0 / width);
    float coverage = saturate(halfValue(mad(value, reciprocal, 0.5)));
    if (constants.unbounded == 0)
    {
        float upper = saturate(halfValue(mad(halfValue(value - 1.0), reciprocal, 0.5)));
        coverage = halfValue(mad(upper, -coverage, coverage));
    }
    return f16tof32(f32tof16(constants.color * coverage) & 0xffffu);
}
