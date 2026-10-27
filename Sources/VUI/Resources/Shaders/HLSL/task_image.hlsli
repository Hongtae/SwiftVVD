//
//  File: task_image.hlsli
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
#include "primitive_color.rte16.p16c.frag.hlsl"

[[vk::combinedImageSampler]] [[vk::binding(0, 0)]] Texture2D<float4> imageTexture;
[[vk::combinedImageSampler]] [[vk::binding(0, 0)]] SamplerState imageSampler;
[[vk::binding(1, 0)]] ByteAddressBuffer transferTables;
#ifndef IMAGE_COVERAGE
[[vk::input_attachment_index(1)]] [[vk::binding(7, 0)]] SubpassInput<float2> clipInput;
#endif

#include "image_filtering.hlsli"

#ifdef AFFINE_IMAGE_COORDINATES
#include "float_fma.hlsli"
[[vk::binding(0, 3)]] ByteAddressBuffer affineCoordinates;
#endif

half decodeImageComponent(half input)
{
    uint bits = f32tof16(float(input));
    uint bin = (bits & 0x7fffu) >> 3;
    uint packed = transferTables.Load((4096u + (bin & ~1u)) * 2u);
    uint result = (packed >> ((bin & 1u) * 16u)) & 0x7fffu;
    return half(f16tof32(result | (bits & 0x8000u)));
}

#ifdef IMAGE_PAINT_ONLY
half4 taskImagePaint(FragmentInput input)
#else
half4 taskImageColor(FragmentInput input)
#endif
{
    float2 coordinate = input.color.xy;
#ifdef AFFINE_IMAGE_COORDINATES
    // Window repetition consumes the original varying before frac. Rebuilding
    // its plane can move an exact period boundary to the other end of the tile.
    [branch] if ((constants.imageFlags & 32u) == 0u)
    {
        float2 samplePosition = input.rasterPosition.xy - asfloat(affineCoordinates.Load2(24));
        coordinate = roundFusedMultiplyAdd(samplePosition.xx, asfloat(affineCoordinates.Load2(0)),
            roundFusedMultiplyAdd(samplePosition.yy, asfloat(affineCoordinates.Load2(8)),
                                 asfloat(affineCoordinates.Load2(16))));
    }
#endif
    if (constants.imageFlags & 32u)
        coordinate = mad(frac(coordinate), float2(constants.windowWidth, constants.windowHeight),
            float2(constants.windowX, constants.windowY));
    half4 sampled;
    [branch] if ((constants.imageFlags & 128u) != 0)
        sampled = half4(sampleRGBA8Linear(imageTexture, coordinate));
    else
        sampled = half4(imageTexture.SampleBias(imageSampler, coordinate, -0.25));
    if (constants.imageFlags & 2u) sampled = sampled.aaaa;
    else if (constants.imageFlags & 4u)
    {
        half4 straight = sampled.a > half(0.001) ? half4(sampled.rgb / sampled.a, sampled.a) : half4(0, 0, 0, 0);
        sampled = half4(half3(decodeImageComponent(straight.r), decodeImageComponent(straight.g),
                             decodeImageComponent(straight.b)) * straight.a, straight.a);
    }
#ifdef IMAGE_PAINT_ONLY
    return sampled * half4(constants.tintR, constants.tintG, constants.tintB, constants.tintA);
#else
    half4 paint = sampled * half4(constants.tintR, constants.tintG, constants.tintB, constants.tintA);
    FragmentInput shape = input;
    shape.color = 1.0;
#ifdef RASTER_IMAGE_COORDINATES
    float2 shapePosition = input.rasterPosition.xy - asfloat(affineCoordinates.Load2(56));
    shape.position = roundFusedMultiplyAdd(shapePosition.xx, asfloat(affineCoordinates.Load2(32)),
        roundFusedMultiplyAdd(shapePosition.yy, asfloat(affineCoordinates.Load2(40)),
                             asfloat(affineCoordinates.Load2(48))));
#endif
    half coverage = half(task_image_shape(shape).r) * half(constants.shapeAlpha);
    half mask = half(1);
#ifndef IMAGE_COVERAGE
    if (constants.imageFlags & 1u) mask = half(clipInput.SubpassLoad().r);
#endif
    half4 color = paint * (mask * coverage);
    return constants.imageFlags & 8u ? color.aaaa : color;
#endif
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
