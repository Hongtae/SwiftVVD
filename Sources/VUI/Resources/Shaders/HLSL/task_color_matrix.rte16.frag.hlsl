//
//  File: task_color_matrix.rte16.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "half_rounding.hlsli"

#ifndef COLOR_OUTPUT
#define COLOR_OUTPUT SV_Target0
#endif

#ifndef COLOR_ATTACHMENT
#define COLOR_ATTACHMENT 0
#endif

[[vk::input_attachment_index(COLOR_ATTACHMENT)]] [[vk::binding(7, 0)]] SubpassInput<float4> colorInput;
[[vk::binding(0, 0)]] ByteAddressBuffer transferTables;

struct Constants { uint2 c0, c1, c2, c3, bias; uint state; };
[[vk::push_constant]] ConstantBuffer<Constants> constants;

half4 unpack(uint2 value)
{
    return half4(f16tof32(uint4(value.x & 65535u, value.x >> 16,
                                value.y & 65535u, value.y >> 16)));
}

half3 matrixTransfer(half3 input, bool decoding)
{
    uint3 bits = f32tof16(float3(input));
    uint3 bin = (bits & 0x7fffu) >> 3;
    uint table = decoding ? 4096u : 0u;
    uint3 packed = uint3(transferTables.Load((table + (bin.x & ~1u)) * 2u),
                         transferTables.Load((table + (bin.y & ~1u)) * 2u),
                         transferTables.Load((table + (bin.z & ~1u)) * 2u));
    uint3 converted = (packed >> ((bin & 1u) * 16u)) & 0x7fffu;
    return half3(f16tof32(converted | (bits & 0x8000u)));
}

half4 matrixStraight(half4 input)
{
    return input.a > half(f16tof32(0x1419u))
        ? half4(input.rgb / input.a, input.a) : half4(0, 0, 0, 0);
}

// Every Half product is exact in Float. Keep the low part of the sum
// (TwoSum) so an inexact Float midpoint still rounds to the correct Half.
half4 matrixAccumulate(half scalar, half4 column, half4 accumulator)
{
    precise float4 product = float(scalar) * float4(column);
    precise float4 addend = float4(accumulator);
    precise float4 sum = product + addend;
    precise float4 part = sum - product;
    precise float4 residual = (product - (sum - part)) + (addend - part);
    // Truncate toward zero and set the low bit for any inexact result.
    // An unordered residual leaves nonfinite sums unchanged.
    uint4 sticky = uint4(abs(residual) > 0.0);
    uint4 towardZero = (asuint(sum) ^ asuint(residual)) >> 31u;
    uint4 odd = (asuint(sum) - (sticky & towardZero)) | sticky;
    // Round explicitly. Intermediate Half casts can be optimized away
    // when the next accumulation widens the value immediately.
    float4 v = asfloat(odd);
    return half4(round_to_half_rte(v.r), round_to_half_rte(v.g),
                 round_to_half_rte(v.b), round_to_half_rte(v.a));
}

float4 task_color_matrix() : COLOR_OUTPUT
{
    half4 source = half4(colorInput.SubpassLoad());
    uint kind = (constants.state >> 21) & 7u;
    bool recover = (constants.state & (1u << 16)) != 0;
    bool transfer = (constants.state & (1u << 17)) != 0;
    bool associate = (constants.state & (1u << 18)) != 0;
    bool straight = (constants.state & (1u << 19)) != 0;
    if (recover) source = matrixStraight(source);
    if (transfer) source.rgb = matrixTransfer(source.rgb, true);
    if (associate) source.rgb *= source.a;
    else if (straight) source = matrixStraight(source);

    half4 c0 = unpack(constants.c0);
    half4 value;
    if (kind == 0) value = source * c0;
    else if (kind == 1) value = source.a * c0;
    else
    {
        half4 c1 = unpack(constants.c1);
        half4 c2 = unpack(constants.c2);
        half4 bias = unpack(constants.bias);
        // Keep the initial Half product separate from the following fused steps.
        precise half4 result = source.g * c1;
        result = matrixAccumulate(source.r, c0, result);
        result = matrixAccumulate(source.b, c2, result);
        if (kind == 2) value = half4(result.rgb, source.a);
        else if (kind == 3) value = half4(matrixAccumulate(source.a, bias, result).rgb, source.a);
        else
        {
            result = matrixAccumulate(source.a, unpack(constants.c3), result);
            value = result + bias;
        }
    }
    if (associate) value = matrixStraight(value);
    else if (straight) value.rgb *= value.a;
    if (transfer) value.rgb = matrixTransfer(value.rgb, false);
    if (recover) value.rgb *= value.a;
    return float4(value);
}
