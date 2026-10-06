//
//  File: layer_image.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef COLOR_OUTPUT
#define COLOR_OUTPUT SV_Target0
#endif

#include "image.hlsli"

#ifdef LAYER_IMAGE_MASKED
[[vk::input_attachment_index(1)]] [[vk::binding(8, 0)]] SubpassInput<float2> clipInput;
#endif

struct Constants { float4 window; half4 tint; uint channels; };
[[vk::push_constant]] ConstantBuffer<Constants> constants;

float4 layer_image(FragmentInput input) : COLOR_OUTPUT
{
    float2 uv = clamp(input.textureCoordinate, constants.window.xy, constants.window.zw);
    half4 sampled = half4(imageTexture.SampleBias(imageSampler, uv, -0.25));
    if ((constants.channels & 1) != 0) sampled = sampled.rrrr;
    half4 color = sampled * constants.tint;
#ifdef LAYER_IMAGE_MASKED
    color *= half(clipInput.SubpassLoad().r);
#endif
    return float4((constants.channels & 2) != 0 ? color.aaaa : color);
}
