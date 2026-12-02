//
// File: path_blend_color_task.frag.hlsl
// Author: Hongtae Kim (tiff2766@gmail.com)
// Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifdef COLOR_BLEND_HALF
#define BLEND_VALUE half
#define BLEND_VALUE3 half3
#define BLEND_VALUE4 half4
#else
#define BLEND_ROUND(value) f16tof32(f32tof16(value))
#endif
#include "color_blend.hlsli"

#ifndef COLOR_OUTPUT
#define COLOR_OUTPUT SV_Target0
#endif
#ifndef COLOR_INPUT
#define COLOR_INPUT 0
#endif

struct PathColor {
    float4 axes;
    float2 origin;
    float depth;
    float coverage0;
    float coverage1;
    uint color01;
    uint color23;
    uint blendFunction;
    uint flags;
};
[[vk::push_constant]] ConstantBuffer<PathColor> paint;
[[vk::input_attachment_index(1)]] [[vk::binding(7, 0)]] SubpassInput<float2> accumulator;
[[vk::input_attachment_index(COLOR_INPUT)]] [[vk::binding(8, 0)]] SubpassInput<float4> colorInput;

struct PathColorOutput {
    float4 color : COLOR_OUTPUT;
    float4 coverage : SV_Target1;
};

PathColorOutput path_blend_color_task() {
    float2 previous = accumulator.SubpassLoad();
    float winding = abs(previous.y);
    float coverage = paint.flags & 8 ? previous.y : saturate(winding);
    if (paint.flags & 2) {
        float fraction = f16tof32(f32tof16(frac(winding)));
        float integral = f16tof32(f32tof16(winding - fraction));
        coverage = uint(integral) & 1 ? f16tof32(f32tof16(1 - fraction)) : fraction;
    }
    if (paint.flags & 1) {
        coverage = f16tof32(f32tof16(coverage * previous.x));
    }
    BLEND_VALUE4 source = BLEND_VALUE4(f16tof32(uint4(
        paint.color01, paint.color01 >> 16, paint.color23, paint.color23 >> 16)));
    PathColorOutput result;
    if (paint.flags & 4) {
        BLEND_VALUE4 target = BLEND_ROUND(BLEND_VALUE4(colorInput.SubpassLoad()));
        BLEND_VALUE4 blended = compose_color(paint.blendFunction, source, target);
        result.color = BLEND_ROUND(lerp(target, blended, BLEND_VALUE(coverage)));
    } else {
        result.color = BLEND_ROUND(source * BLEND_VALUE(coverage));
#if COLOR_INPUT == 2
        if ((paint.flags & 16) && all(colorInput.SubpassLoad() == 0.0)) {
            // Source-over has no destination contribution for clear RGBA.
            // Choose the UNORM8 code before the attachment converts it.
            result.color = round(saturate(result.color) * 255.0) / 255.0;
        }
#endif
    }
    result.coverage = 0;
    return result;
}
