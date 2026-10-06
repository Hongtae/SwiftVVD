//
//  File: task_image.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef COLOR_OUTPUT
#define COLOR_OUTPUT SV_Target0
#endif

#define HARD_COVERAGE
#define IMAGE_PAINT
#define primitive_color task_image_shape
#include "primitive_color.frag.hlsl"

[[vk::combinedImageSampler]] [[vk::binding(0, 0)]] Texture2D<float4> imageTexture;
[[vk::combinedImageSampler]] [[vk::binding(0, 0)]] SamplerState imageSampler;
[[vk::binding(1, 0)]] ByteAddressBuffer transferTables;
#ifndef IMAGE_COVERAGE
[[vk::input_attachment_index(1)]] [[vk::binding(7, 0)]] SubpassInput<float2> clipInput;
#endif

half decodeImageComponent(half input)
{
    uint bits = f32tof16(float(input));
    uint bin = (bits & 0x7fffu) >> 3;
    uint packed = transferTables.Load((4096u + (bin & ~1u)) * 2u);
    uint result = (packed >> ((bin & 1u) * 16u)) & 0x7fffu;
    return half(f16tof32(result | (bits & 0x8000u)));
}

half4 taskImageColor(FragmentInput input)
{
    half4 sampled = half4(imageTexture.SampleBias(imageSampler, input.color.xy, -0.25));
    if (constants.imageFlags & 2u) sampled = sampled.aaaa;
    else if (constants.imageFlags & 4u)
    {
        half4 straight = sampled.a > half(0.001) ? half4(sampled.rgb / sampled.a, sampled.a) : half4(0, 0, 0, 0);
        sampled = half4(half3(decodeImageComponent(straight.r), decodeImageComponent(straight.g),
                             decodeImageComponent(straight.b)) * straight.a, straight.a);
    }
    half4 paint = sampled * half4(constants.tintR, constants.tintG, constants.tintB, constants.tintA);
    FragmentInput shape = input;
    shape.color = 1.0;
    half coverage = half(task_image_shape(shape).r) * half(constants.shapeAlpha);
    half mask = half(1);
#ifndef IMAGE_COVERAGE
    if (constants.imageFlags & 1u) mask = half(clipInput.SubpassLoad().r);
#endif
    half4 color = paint * (mask * coverage);
    return constants.imageFlags & 8u ? color.aaaa : color;
}

#ifndef IMAGE_COVERAGE
#ifndef IMAGE_OUTPUT_TYPE
#define IMAGE_OUTPUT_TYPE float4
#endif
IMAGE_OUTPUT_TYPE task_image(FragmentInput input) : COLOR_OUTPUT
{
    return IMAGE_OUTPUT_TYPE(taskImageColor(input));
}
#endif
