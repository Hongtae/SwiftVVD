//
//  File: primitive_image.rte16.wout.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "image.hlsli"
#include "half_rounding.hlsli"
#if !defined(IMAGE_COMPOSITING) && !defined(QUADRATIC_IMAGE_SAMPLING)
#define IMAGE_TILE_PLANE
#endif
#define IMAGE_PRIMITIVE
#include "image_mapping.hlsli"

float halfValue(float x) { return f16tof32(f32tof16(x) & 0xffffu); }
float4 halfValue(float4 x) { return f16tof32(f32tof16(x) & 0xffffu); }

[[vk::binding(0, 1)]] ByteAddressBuffer imageTransferTables;

half transferImageComponent(half input, bool toLinear)
{
    uint bits = f32tof16(input);
    uint bin = (bits & 0x7fffu) >> 3;
    uint base = toLinear ? 4096u : 0u;
    uint packed = imageTransferTables.Load((base + (bin & ~1u)) * 2u);
    uint result = (packed >> ((bin & 1u) * 16u)) & 0x7fffu;
    return half(f16tof32(result | (bits & 0x8000u)));
}

#ifdef IMAGE_COMPOSITING
#define BLEND_VALUE half
#define BLEND_VALUE3 half3
#define BLEND_VALUE4 half4
#include "blend_functions.hlsli"
// The second binding shares the fixed combined texture-sampler layout even
// though integer backdrop reads do not use its sampler.
[[vk::combinedImageSampler]] [[vk::binding(1, 0)]] Texture2D<float4> backdropTexture;
[[vk::combinedImageSampler]] [[vk::binding(1, 0)]] SamplerState backdropSampler;
#endif

#ifdef QUADRATIC_IMAGE_SAMPLING
#include "image_quadratic.hlsli"
#else
#define SRGB_TRANSPORT_SET 1
#include "srgb8_transport.hlsli"
#include "srgb8_sampling.hlsli"
#endif

#ifdef IMAGE_WIDE_SOURCE_OVER
#include "normalized_image_source_over.hlsli"
[[vk::input_attachment_index(0)]] [[vk::binding(8, 0)]] SubpassInput<float4> destinationInput;
#define IMAGE_COLOR_OUTPUT float4
#else
#define IMAGE_COLOR_OUTPUT half4
#endif

#ifdef IMAGE_TILE_PLANE
#include "primitive_tile_center.hlsli"

float2 tileValue(float2 position, int2 origin, int2 step, int2 exponent, bool transposed)
{
    int2 center = (int2(position) & 31) * 2 + 1;
    if (transposed) center = center.yx;
    int2 value = origin + step * center;
    return float2(tileCenter(value.x, exponent.x), tileCenter(value.y, exponent.y));
}
#endif

IMAGE_COLOR_OUTPUT primitive_image(FragmentInput input, float4 position : SV_Position) : SV_Target0
{
    float2 rectangle = input.textureCoordinate;
#ifdef IMAGE_TILE_PLANE
    if ((constants.flags & (1u << 19)) != 0)
        rectangle = tileValue(position.xy, asint(constants.firstCaps), asint(constants.lastCaps),
                              asint(constants.trailingOffset), (constants.flags & (1u << 20)) != 0);
#endif
    float2 distance = abs(rectangle) - constants.edges;
    float d = max(distance.x, distance.y);
    // Preserve the binary16 boundaries through driver optimization. The
    // distance and quotient still use Float32 before the ramp narrows.
    float width = round_to_half_rte(round_to_half_rte(fwidth(d)) * 0.5);
    float t = round_to_half_rte(saturate((width - d) / (width + width)));
    float coverage;
    if (constants.kind == 11)
    {
        float2 footprint = fwidth(input.textureCoordinate);
        float2 lower = max(mad(-footprint, 0.5, input.textureCoordinate), -constants.edges);
        float2 upper = min(mad(footprint, 0.5, input.textureCoordinate), constants.edges);
        float2 overlap = max(upper - lower, 0.0);
        coverage = halfValue(saturate((overlap.x * overlap.y) / (footprint.x * footprint.y)));
    }
    else
    {
        coverage = constants.kind == 1 ? 1.0 : (constants.flags & 1) == 0
            ? (d < width ? 1.0 : 0.0)
            : round_to_half_rte(round_to_half_rte(t * t) *
                                round_to_half_rte(mad(t, -2.0, 3.0)));
    }
    float2 paintPosition = (constants.flags & (1u << 16)) != 0
        ? mad(position.xy, constants.viewportToClip.xy, constants.viewportToClip.zw)
        : input.color.xy;
#ifdef IMAGE_TILE_PLANE
    if ((constants.flags & (1u << 17)) != 0)
        paintPosition = tileValue(position.xy, asint(constants.orientationX), asint(constants.orientationY),
                                  asint(constants.orientationOffset), (constants.flags & (1u << 18)) != 0);
#endif
    float2 coordinate = imageCoordinate(paintPosition);
    half4 sampled;
#ifdef QUADRATIC_IMAGE_SAMPLING
    uint imageWidth, imageHeight;
    imageTexture.GetDimensions(imageWidth, imageHeight);
    float2 size = float2(imageWidth, imageHeight);
    sampled = reconstructQuadraticImage(coordinate, size,
        float4(0.5, 0.5, size - 0.5), true, (constants.flags & 128u) != 0);
#else
    if ((constants.flags & 32u) != 0)
    {
        uint width, height;
        imageTexture.GetDimensions(width, height);
        sampled = half4(sampleSRGB8LinearPixel(coordinate * float2(width, height)));
    }
    else if ((constants.flags & 128u) != 0)
        sampled = half4(sampleRGBA8Linear(imageTexture, coordinate));
    else
        sampled = half4(sampleImage(coordinate));
#endif
    if ((constants.flags & 2) != 0)
    {
        float alpha = halfValue(halfValue(sampled.a * constants.tint.a) * coverage);
        if ((constants.flags & 4) != 0) alpha = halfValue(1.0 - alpha);
        return IMAGE_COLOR_OUTPUT(alpha.xxxx);
    }
    if (constants.usesImageAlpha == 0 && (constants.flags & 8) != 0)
    {
        sampled = half4(halfValue(float4(sampled)));
        if (sampled.a > halfValue(0.001))
        {
            half3 straight = sampled.rgb / sampled.a;
            bool toLinear = (constants.flags & 16) != 0;
            half3 transferred = half3(transferImageComponent(straight.r, toLinear),
                transferImageComponent(straight.g, toLinear), transferImageComponent(straight.b, toLinear));
            sampled = half4(halfValue(float4(transferred * sampled.a, sampled.a)));
        }
        else sampled = half4(0, 0, 0, 0);
    }
    half4 color = (constants.usesImageAlpha ? sampled.aaaa : sampled) *
                  half4(constants.tint);
#ifdef IMAGE_COMPOSITING
    half4 src = half4(color);
    half4 dst = half4(backdropTexture.Load(int3(int2(position.xy), 0)));
    half4 result;
    switch (constants.flags >> 8)
    {
        case 6: result = compose_color_dodge(src, dst); break;
        case 7: result = compose_color_burn(src, dst); break;
        case 8: result = compose_soft_light(src, dst); break;
        case 13: result = compose_saturation(src, dst); break;
        case 20: result = compose_source_atop(src, dst); break;
        case 21: result = compose_destination_over(src, dst); break;
        case 26: result = compose_plus_darker(src, dst); break;
        case 27: result = compose_plus_lighter(src, dst); break;
        default: result = src + dst * (half(1.0) - src.a); break;
    }
    return lerp(dst, result, half(coverage));
#elif defined(IMAGE_WIDE_SOURCE_OVER)
    return normalizedImageSourceOverWide(float4(color * half(coverage)), destinationInput.SubpassLoad());
#else
    return color * half(coverage);
#endif
}
