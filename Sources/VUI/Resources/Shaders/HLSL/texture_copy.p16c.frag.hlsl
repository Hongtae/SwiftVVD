//
//  File: texture_copy.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "image.hlsli"
#include "half_rounding.hlsli"
[[vk::binding(1, 0)]] ByteAddressBuffer transferTables;

struct Constants
{
    int2 origin;
    uint transfer;
    uint truncateSample;
    uint floatOutput;
    uint unormOutput;
};
[[vk::push_constant]] ConstantBuffer<Constants> constants;

float sampleHalf(float value)
{
    if (!constants.truncateSample) return round_to_half_rte(value);

    // A Float32 texture sample narrows toward zero. Clear the discarded
    // fraction directly so a pack/unpack pair cannot lose the rounding step.
    uint bits = asuint(value);
    uint magnitude = bits & 0x7fffffffu;
    uint sign = bits & 0x80000000u;
    if (magnitude >= 0x7f800000u) return value;
    if (magnitude < 0x33800000u) return asfloat(sign);

    // Below the first normal Half, spacing stays fixed at 2^-24.
    // Finite overflow saturates at 65504 in either direction.
    uint exponent = magnitude >> 23;
    uint shift = 126u - min(exponent, 113u);
    uint truncated = min(magnitude, 0x477fe000u) & (0xffffffffu << shift);
    return asfloat(sign | truncated);
}

float transferComponent(float value)
{
    uint bits = f32tof16(value);
    uint bin = (bits & 0x7fffu) >> 3;
    uint offset = constants.transfer == 1 ? 4096u : 0u;
    uint packed = transferTables.Load((offset + (bin & ~1u)) * 2u);
    uint result = (packed >> ((bin & 1u) * 16u)) & 0x7fffu;
    return f16tof32(result | (bits & 0x8000u));
}

float storeUNorm16(float value)
{
    if (!(value > 0.0)) return 0.0;
    if (value >= 1.0) return 1.0;
    // The input is a Half value. Form its exact rational product with 65535
    // before rounding: a Float32 multiply can turn either side of a tie into
    // the tie itself. Quantizing first also keeps attachment conversion exact.
    uint bits = f32tof16(value);
    uint exponent = (bits >> 10) & 31u;
    uint significand = (bits & 1023u) | (exponent == 0 ? 0u : 1024u);
    uint shift = exponent == 0 ? 24u : 25u - exponent;
    uint product = significand * 65535u;
    uint integral = product >> shift;
    uint remainder = product & ((1u << shift) - 1u);
    uint halfway = 1u << (shift - 1u);
    if (remainder > halfway || (remainder == halfway && (integral & 1u))) integral += 1u;
    return float(integral) / 65535.0;
}

float4 storeColor(float4 color)
{
    if (constants.unormOutput)
        return float4(storeUNorm16(color.r), storeUNorm16(color.g), storeUNorm16(color.b), storeUNorm16(color.a));
    return color;
}

float4 texture_copy(FragmentInput input, float4 position : SV_Position) : SV_Target0
{
    float4 value = imageTexture.Load(int3(int2(position.xy) + constants.origin, 0));
    float4 sampled = float4(sampleHalf(value.r), sampleHalf(value.g), sampleHalf(value.b), sampleHalf(value.a));
    if (constants.transfer == 0) return storeColor(sampled);
    if (!(sampled.a > f16tof32(0x1419u))) return 0;
    float3 straight = float3(round_to_half_rte(sampled.r / sampled.a),
                             round_to_half_rte(sampled.g / sampled.a),
                             round_to_half_rte(sampled.b / sampled.a));
    float3 converted = float3(transferComponent(straight.r), transferComponent(straight.g), transferComponent(straight.b));
    float3 associated = converted * sampled.a;
    if (!constants.floatOutput)
        associated = float3(round_to_half_rte(associated.r),
                            round_to_half_rte(associated.g),
                            round_to_half_rte(associated.b));
    return storeColor(float4(associated, sampled.a));
}
