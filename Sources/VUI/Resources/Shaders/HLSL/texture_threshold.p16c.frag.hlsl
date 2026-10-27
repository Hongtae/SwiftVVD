//
//  File: texture_threshold.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef COLOR_OUTPUT
#define COLOR_OUTPUT SV_Target0
#endif
#include "image.hlsli"

#ifdef TEXTURE_THRESHOLD_MASKED
[[vk::input_attachment_index(1)]] [[vk::binding(8, 0)]] SubpassInput<float2> clipInput;
#endif

struct Constants {
    float4 window;
    float4 color;
    float scale;
    float bias;
    uint unbounded;
    uint channels;
};
[[vk::push_constant]] ConstantBuffer<Constants> constants;

float halfValue(float x) { return f16tof32(f32tof16(x) & 0xffffu); }

float4 texture_threshold(FragmentInput input) : COLOR_OUTPUT {
    float2 uv = clamp(input.textureCoordinate, constants.window.xy, constants.window.zw);
    float4 sampled = imageTexture.Sample(imageSampler, uv);
    float alpha = halfValue(sampled[constants.channels & 3]);
    float value = halfValue(mad(alpha, constants.scale, constants.bias));
    float width = max(halfValue(fwidth(value)), f16tof32(0x1419));
    float reciprocal = halfValue(1.0 / width);
    float coverage = saturate(halfValue(mad(value, reciprocal, 0.5)));
    if (constants.unbounded == 0) {
        float upper = saturate(halfValue(mad(halfValue(value - 1.0), reciprocal, 0.5)));
        coverage = halfValue(mad(upper, -coverage, coverage));
    }
    float4 color = f16tof32(f32tof16(constants.color * coverage));
#ifdef TEXTURE_THRESHOLD_MASKED
    color = f16tof32(f32tof16(color * halfValue(clipInput.SubpassLoad().r)));
#endif
    return (constants.channels & 4) != 0 ? color.aaaa : color;
}
