//
//  File: path_image_task.frag.hlsl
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

struct ImageOutput { float4 color : COLOR_OUTPUT; float4 coverage : SV_Target1; };
ImageOutput path_image_task(ImageInput input) {
    half winding = abs(half(accumulator.SubpassLoad().y));
    half coverage;
    if (((paint.state >> 6) & 31) == 17) {
        half part = half(frac(float(winding)));
        half whole = winding - part;
        coverage = uint(whole) & 1 ? half(1) - part : part;
    } else coverage = saturate(winding);
    float2 coordinate = mad(frac(input.coordinate),
        float2(paint.windowWidth, paint.windowHeight), float2(paint.windowX, paint.windowY));
    half4 color = half4(imageTexture.SampleBias(imageSampler, coordinate, -0.25));
    if (paint.imageFlags & 1024u) {
        half4 tint = half4(f16tof32(paint.tint0), f16tof32(paint.tint0 >> 16),
            f16tof32(paint.tint1), f16tof32(paint.tint1 >> 16));
        color *= tint;
    }
    ImageOutput result;
    result.color = float4(color * coverage);
    result.coverage = 0;
    return result;
}
