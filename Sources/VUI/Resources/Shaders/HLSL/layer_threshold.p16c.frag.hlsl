//
//  File: layer_threshold.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef COLOR_OUTPUT
#define COLOR_OUTPUT SV_Target2
#endif
#ifndef COLOR_ATTACHMENT
#define COLOR_ATTACHMENT 2
#endif

#include "image.hlsli"

[[vk::input_attachment_index(COLOR_ATTACHMENT)]] [[vk::binding(7, 0)]] SubpassInput<float4> layerInput;

struct Constants {
    float4 color;
    float scale;
    float bias;
    uint unbounded;
    uint channels;
};

[[vk::push_constant]] ConstantBuffer<Constants> constants;

float halfValue(float x) {
    return f16tof32(f32tof16(x) & 0xffffu);
}

float4 layer_threshold(FragmentInput input) : COLOR_OUTPUT {
    float alpha = halfValue(layerInput.SubpassLoad()[constants.channels & 3]);
    float value = halfValue(mad(alpha, constants.scale, constants.bias));
    float width = max(halfValue(fwidth(value)), f16tof32(0x1419));
    float reciprocal = halfValue(1.0 / width);
    float coverage = saturate(halfValue(mad(value, reciprocal, 0.5)));
    if (constants.unbounded == 0) {
        float upper = saturate(halfValue(mad(halfValue(value - 1.0), reciprocal, 0.5)));
        coverage = halfValue(mad(upper, -coverage, coverage));
    }
    float4 color = f16tof32(f32tof16(constants.color * coverage));
    return (constants.channels & 4) != 0 ? color.aaaa : color;
}
