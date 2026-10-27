//
//  File: task_resolve_alpha.rte16.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "half_rounding.hlsli"
#include "srgb8_transport.hlsli"

[[vk::input_attachment_index(0)]] [[vk::binding(7, 0)]] SubpassInput<float4> colorInput;
[[vk::binding(0, 0)]] ByteAddressBuffer transferTables;
struct Constants { uint firstBank; };
[[vk::push_constant]] ConstantBuffer<Constants> constants;

float3 alphaTransfer(float3 input, uint bank)
{
    uint3 bits = f32tof16(float3(input));
    uint3 bin = (bits & 0x7fffu) >> 3;
    uint table = bank * 4096u;
    uint3 packed = uint3(transferTables.Load((table + (bin.x & ~1u)) * 2u),
                         transferTables.Load((table + (bin.y & ~1u)) * 2u),
                         transferTables.Load((table + (bin.z & ~1u)) * 2u));
    uint3 converted = (packed >> ((bin & 1u) * 16u)) & 0x7fffu;
    return f16tof32(converted | (bits & 0x8000u));
}

float3 alphaRound(float3 value)
{
    return float3(round_to_half_rte(value.r), round_to_half_rte(value.g),
                  round_to_half_rte(value.b));
}

float4 task_resolve_alpha() : SV_Target0
{
    float4 sampled = colorInput.SubpassLoad();
    if (constants.firstBank == 2)
    {
        half4 source = half4(sampled);
        source.rgb = half3(alphaTransfer(float3(source.rgb), 1));
        return float4(source);
    }
    if (constants.firstBank == 3)
    {
        half4 source = half4(sampled);
        half4 straight = half4(source.rgb / source.a, source.a);
        source = source.a > half(f16tof32(0x1419u)) ? straight : half4(0, 0, 0, 0);
        source.rgb = half3(alphaTransfer(float3(source.rgb), 0)) * source.a;
        return float4(source);
    }
    if (constants.firstBank == 0) sampled.rgb = srgb12Half(srgb12Codes(sampled.rgb));
    float4 source = float4(alphaRound(sampled.rgb), round_to_half_rte(sampled.a));
    if (source.a > f16tof32(0x1419u) && source.a < f16tof32(0x3bfeu))
    {
        precise float3 straight = alphaRound(source.rgb / source.a);
        precise float3 associated = alphaRound(alphaTransfer(straight, constants.firstBank) * source.a);
        source.rgb = alphaTransfer(associated, constants.firstBank ^ 1u);
    }
    if (constants.firstBank == 0) source.rgb = srgb8Store(source.rgb);
    return source;
}
