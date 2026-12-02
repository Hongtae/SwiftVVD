//
//  File: path_color_task.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef COLOR_OUTPUT
#define COLOR_OUTPUT SV_Target0
#endif

struct PathColor {
    float4 axes;
    float2 origin;
    float depth;
    float coverage0;
    float coverage1;
    uint color01;
    uint color23;
#ifdef COLOR_INPUT
    uint roundsClearStore;
#endif
};
[[vk::push_constant]] ConstantBuffer<PathColor> paint;
[[vk::input_attachment_index(1)]] [[vk::binding(7, 0)]] SubpassInput<float2> accumulator;
#ifdef COLOR_INPUT
[[vk::input_attachment_index(COLOR_INPUT)]] [[vk::binding(8, 0)]] SubpassInput<float4> colorInput;
#endif

#ifndef PATH_OUTPUT_TYPE
#define PATH_OUTPUT_TYPE float4
#endif

struct PathColorOutput {
    PATH_OUTPUT_TYPE color : COLOR_OUTPUT;
    float4 coverage : SV_Target1;
};

PathColorOutput path_color_task() {
    float winding = abs(accumulator.SubpassLoad().y);
#ifdef EVEN_ODD
    float fraction = f16tof32(f32tof16(frac(winding)));
    float integral = f16tof32(f32tof16(winding - fraction));
    float coverage = uint(integral) & 1 ? f16tof32(f32tof16(1 - fraction)) : fraction;
#else
    float coverage = saturate(winding);
#endif
    float4 color = f16tof32(uint4(paint.color01, paint.color01 >> 16, paint.color23, paint.color23 >> 16));
    float4 source = f16tof32(f32tof16(color * coverage));
#ifdef COLOR_INPUT
    if (paint.roundsClearStore && all(colorInput.SubpassLoad() == 0.0)) {
        // A clear destination contributes nothing to source-over.
        source = round(saturate(source) * 255.0) / 255.0;
    }
#endif
    PathColorOutput result;
    result.color = PATH_OUTPUT_TYPE(source);
    result.coverage = 0;
    return result;
}
