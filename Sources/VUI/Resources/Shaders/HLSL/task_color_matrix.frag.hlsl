//
//  File: task_color_matrix.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef COLOR_OUTPUT
#define COLOR_OUTPUT SV_Target0
#endif

#ifndef COLOR_ATTACHMENT
#define COLOR_ATTACHMENT 0
#endif

[[vk::input_attachment_index(COLOR_ATTACHMENT)]] [[vk::binding(7, 0)]] SubpassInput<float4> colorInput;

struct Constants { uint2 c0, c1, c2, c3, bias; uint state; };
[[vk::push_constant]] ConstantBuffer<Constants> constants;

half4 unpack(uint2 value)
{
    return half4(f16tof32(uint4(value.x & 65535u, value.x >> 16,
                                value.y & 65535u, value.y >> 16)));
}

float4 task_color_matrix() : COLOR_OUTPUT
{
    half4 source = half4(colorInput.SubpassLoad());
    uint kind = (constants.state >> 21) & 7u;
    half4 c0 = unpack(constants.c0);
    if (kind == 0) return float4(source * c0);
    if (kind == 1) return float4(source.a * c0);

    bool straight = (constants.state & (1u << 19)) != 0;
    if (straight)
        source = source.a > half(f16tof32(0x1419u))
            ? half4(source.rgb / source.a, source.a) : half4(0, 0, 0, 0);

    half4 c1 = unpack(constants.c1);
    half4 c2 = unpack(constants.c2);
    half4 bias = unpack(constants.bias);
    // Keep the initial Half product separate from the following fused steps.
    precise half4 value = source.g * c1;
    value = mad(source.r, c0, value);
    value = mad(source.b, c2, value);
    if (kind == 2) return float4(half4(value.rgb, source.a));
    if (kind == 3) return float4(half4(mad(source.a, bias.rgb, value.rgb), source.a));
    value = mad(source.a, unpack(constants.c3), value);
    value += bias;
    if (straight) value.rgb *= value.a;
    return float4(value);
}
