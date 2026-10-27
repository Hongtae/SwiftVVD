//
//  File: task_blend_image.rte16.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define IMAGE_COVERAGE
#define IMAGE_PAINT_ONLY
#include "task_image.hlsli"

#ifdef IMAGE_BLEND_HALF
#define BLEND_VALUE half
#define BLEND_VALUE3 half3
#define BLEND_VALUE4 half4
#else
#define BLEND_ROUND(value) f16tof32(f32tof16(value))
#endif
#include "color_blend.hlsli"

[[vk::input_attachment_index(1)]] [[vk::binding(7, 0)]] SubpassInput<float2> clipInput;
[[vk::input_attachment_index(0)]] [[vk::binding(8, 0)]] SubpassInput<float4> colorInput;

float4 task_blend_image(FragmentInput input) : SV_Target0
{
    FragmentInput shape = input;
    shape.color = 1.0;
    float coverage = roundHalf(task_image_shape(shape).r * roundHalf(constants.shapeAlpha));
    if (constants.imageFlags & 1u)
        coverage = roundHalf(coverage * roundHalf(clipInput.SubpassLoad().r));
    BLEND_VALUE4 source = BLEND_ROUND(BLEND_VALUE4(taskImagePaint(input)));
    BLEND_VALUE4 target = BLEND_ROUND(BLEND_VALUE4(colorInput.SubpassLoad()));
    BLEND_VALUE4 blended = compose_color(constants.imageFlags >> 16, source, target);
    return BLEND_ROUND(lerp(target, blended, BLEND_VALUE(coverage)));
}
