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
#if defined(IMAGE_COVERAGE) && defined(AFFINE_IMAGE_COORDINATES)
#define IMAGE_HARD_HALF_THRESHOLD
#endif
#define IMAGE_PAINT
#if defined(RASTER_IMAGE_COORDINATES) || defined(IMAGE_PAINT_ONLY)
#define IMAGE_TILE_COORDINATES
#include "primitive_tile_center.hlsli"
#endif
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

half transferImageComponent(half input, bool toLinear)
{
    uint bits = f32tof16(float(input));
    uint bin = (bits & 0x7fffu) >> 3;
    uint base = toLinear ? 4096u : 0u;
    uint packed = transferTables.Load((base + (bin & ~1u)) * 2u);
    uint result = (packed >> ((bin & 1u) * 16u)) & 0x7fffu;
    return half(f16tof32(result | (bits & 0x8000u)));
}

#ifdef IMAGE_PAINT_ONLY
half4 taskImagePaint(FragmentInput input)
#else
half4 taskImageColor(FragmentInput input)
#endif
{
    const uint tiledCoordinates = 1u << 5;
    float2 coordinate = input.color.xy;
#ifdef AFFINE_IMAGE_COORDINATES
    // Nearest and repeating samplers consume the interpolated coordinate.
    // Rebuilding an affine plane can cross an exact texel or tile boundary.
    const uint nearestCoordinates = 1u << 6;
#ifdef IMAGE_COVERAGE
    // An inverse mask extends the quad to the clip bounds. Its extrapolated
    // UVs follow the rasterized triangles across the original image edge.
    const uint interpolatedCoordinates = tiledCoordinates | nearestCoordinates | 16u;
#else
    const uint interpolatedCoordinates = tiledCoordinates | nearestCoordinates;
#endif
    [branch] if ((constants.imageFlags & interpolatedCoordinates) == 0u)
    {
        float2 samplePosition = input.rasterPosition.xy - asfloat(affineCoordinates.Load2(24));
        coordinate = roundFusedMultiplyAdd(samplePosition.xx, asfloat(affineCoordinates.Load2(0)),
            roundFusedMultiplyAdd(samplePosition.yy, asfloat(affineCoordinates.Load2(8)),
                                 asfloat(affineCoordinates.Load2(16))));
    }
#endif
    if (constants.imageFlags & tiledCoordinates)
    {
#ifdef IMAGE_TILE_COORDINATES
        if (constants.imageFlags & (1u << 9))
        {
            int2 center = (int2(input.rasterPosition.xy) & 31) * 2 + 1;
            if (constants.imageFlags & (1u << 10)) center = center.yx;
            int2 value = int2(constants.originU, constants.originV)
                       + int2(constants.stepU, constants.stepV) * center;
            coordinate = float2(tileCenter(value.x, constants.exponentU),
                                tileCenter(value.y, constants.exponentV));
        }
#endif
        coordinate = mad(frac(coordinate), float2(constants.windowWidth, constants.windowHeight),
            float2(constants.windowX, constants.windowY));
    }
    half4 sampled;
    [branch] if ((constants.imageFlags & 128u) != 0)
        sampled = half4(sampleRGBA8Linear(imageTexture, coordinate));
    else
        sampled = half4(imageTexture.SampleBias(imageSampler, coordinate, -0.25));
    const uint decodeSRGB = 1u << 2;
    const uint encodeSRGB = 1u << 8;
    if (constants.imageFlags & 2u) sampled = sampled.aaaa;
    else if (constants.imageFlags & (decodeSRGB | encodeSRGB))
    {
        half4 straight = sampled.a > half(0.001) ? half4(sampled.rgb / sampled.a, sampled.a) : half4(0, 0, 0, 0);
        bool toLinear = (constants.imageFlags & decodeSRGB) != 0;
        sampled = half4(half3(transferImageComponent(straight.r, toLinear), transferImageComponent(straight.g, toLinear),
                             transferImageComponent(straight.b, toLinear)) * straight.a, straight.a);
    }
#ifdef IMAGE_PAINT_ONLY
    return sampled * half4(constants.tintR, constants.tintG, constants.tintB, constants.tintA);
#else
    half4 paint = sampled * half4(constants.tintR, constants.tintG, constants.tintB, constants.tintA);
    FragmentInput shape = input;
    shape.color = 1.0;
#if defined(IMAGE_COVERAGE) && defined(AFFINE_IMAGE_COORDINATES)
    // A clipped quadrilateral carries a pair of local coordinate planes.
    // Helper lanes beyond its internal diagonal use the adjacent plane.
    if ((constants.imageFlags & 16u) != 0 && input.color.w < 0.0)
    {
        uint plane = uint(round(-input.color.w)) - 1u;
        if (input.color.z < 0.0) plane ^= 1u;
        uint offset = plane * 32u;
        float4 gradient = asfloat(affineCoordinates.Load4(offset));
        float4 basis = asfloat(affineCoordinates.Load4(offset + 16u));
        float2 pixel = input.rasterPosition.xy - basis.zw;
        shape.position = roundFusedMultiplyAdd(pixel.yy, gradient.zw,
            roundFusedMultiplyAdd(pixel.xx, gradient.xy, basis.xy));
    }
#endif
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
#ifdef IMAGE_HALF_SOURCE_OVER
#include "normalized_image_source_over.hlsli"
[[vk::input_attachment_index(0)]] [[vk::binding(8, 0)]] SubpassInput<float4> destinationInput;
#endif

IMAGE_OUTPUT_TYPE task_image(FragmentInput input) : COLOR_OUTPUT
{
#ifdef IMAGE_HALF_SOURCE_OVER
    return normalizedImageSourceOverHalf(float4(taskImageColor(input)), destinationInput.SubpassLoad());
#else
    return IMAGE_OUTPUT_TYPE(taskImageColor(input));
#endif
}
#endif
