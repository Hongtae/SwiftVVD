//
//  File: path_image_task.rte16.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef COLOR_OUTPUT
#define COLOR_OUTPUT SV_Target0
#endif

#include "path_image_task.hlsli"
[[vk::combinedImageSampler]] [[vk::binding(0, 0)]] Texture2D<float4> imageTexture;
[[vk::combinedImageSampler]] [[vk::binding(0, 0)]] SamplerState imageSampler;
[[vk::input_attachment_index(1)]] [[vk::binding(7, 0)]] SubpassInput<float2> accumulator;

#ifdef IMAGE_BLEND
#include "image_filtering.hlsli"
#ifdef IMAGE_BLEND_HALF
#define BLEND_VALUE half
#define BLEND_VALUE3 half3
#define BLEND_VALUE4 half4
#else
#define BLEND_ROUND(value) f16tof32(f32tof16(value))
#endif
#include "color_blend.hlsli"
#define IMAGE_VALUE BLEND_VALUE
#define IMAGE_VALUE4 BLEND_VALUE4
#define IMAGE_ROUND(value) BLEND_ROUND(value)
[[vk::input_attachment_index(0)]] [[vk::binding(8, 0)]] SubpassInput<float4> colorInput;
#else
#define IMAGE_VALUE half
#define IMAGE_VALUE4 half4
#define IMAGE_ROUND(value) (value)
#endif

struct ImageOutput { float4 color : COLOR_OUTPUT; float4 coverage : SV_Target1; };
ImageOutput path_image_task(ImageInput input) {
    float2 previous = accumulator.SubpassLoad();
    IMAGE_VALUE winding = abs(IMAGE_ROUND(IMAGE_VALUE(previous.y)));
    IMAGE_VALUE coverage;
    if (((paint.state >> 6) & 31) == 17) {
        IMAGE_VALUE part = IMAGE_ROUND(IMAGE_VALUE(frac(float(winding))));
        IMAGE_VALUE whole = IMAGE_ROUND(winding - part);
        coverage = uint(whole) & 1 ? IMAGE_ROUND(IMAGE_VALUE(1) - part) : part;
    } else coverage = saturate(winding);
    float2 windowOrigin = float2(paint.windowX, paint.windowY);
    float2 windowSize = float2(paint.windowWidth, paint.windowHeight);
    float2 tileCoordinate = input.coordinate;
    float2 rasterX = float2(paint.rasterM00, paint.rasterM01);
    float2 rasterY = float2(paint.rasterM10, paint.rasterM11);
    [branch] if (any(float4(rasterX, rasterY) != 0.0))
    {
        float2 pixel = input.position.xy - float2(paint.viewportX, paint.viewportY);
        float2 uv = mad(pixel.x, rasterX, mad(pixel.y, rasterY, float2(paint.rasterM20, paint.rasterM21)));
        tileCoordinate = (uv - windowOrigin) / windowSize;
    }
    float2 coordinate = mad(frac(tileCoordinate), windowSize, windowOrigin);
    float4 sample;
#ifdef IMAGE_BLEND
    [branch] if (paint.blendState & 2048)
        sample = sampleRGBA8Linear(imageTexture, coordinate);
    else
#endif
        sample = imageTexture.SampleBias(imageSampler, coordinate, -0.25);
    IMAGE_VALUE4 color = IMAGE_ROUND(IMAGE_VALUE4(sample));
    if (paint.imageFlags & 1024u) {
        IMAGE_VALUE4 tint = IMAGE_VALUE4(f16tof32(paint.tint0), f16tof32(paint.tint0 >> 16),
            f16tof32(paint.tint1), f16tof32(paint.tint1 >> 16));
        color = IMAGE_ROUND(color * tint);
    }
    ImageOutput result;
#ifdef IMAGE_BLEND
    if (paint.blendState & 256) {
        coverage = IMAGE_ROUND(coverage * IMAGE_VALUE(previous.x));
    }
    if (paint.blendState & 1024) {
        IMAGE_VALUE4 target = IMAGE_ROUND(IMAGE_VALUE4(colorInput.SubpassLoad()));
        IMAGE_VALUE4 blended = compose_color(paint.blendState & 255, color, target);
        result.color = IMAGE_ROUND(lerp(target, blended, coverage));
    } else {
        result.color = IMAGE_ROUND(color * coverage);
    }
#else
    result.color = float4(color * coverage);
#endif
    result.coverage = 0;
    return result;
}
