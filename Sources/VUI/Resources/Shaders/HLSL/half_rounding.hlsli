//
//  File: half_rounding.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef HALF_ROUNDING_HLSLI
#define HALF_ROUNDING_HLSLI

// Return an exactly representable binary16 value in a Float32 interface.
// Integer rounding keeps the boundary observable without 16-bit stage I/O.
float round_to_half_rte(float value) {
    uint bits = asuint(value);
    uint sign = bits & 0x80000000u;
    uint magnitude = bits & 0x7fffffffu;
    if (magnitude >= 0x7f800000u) return value;
    uint exponent = magnitude >> 23;
    if (exponent >= 113u) {
        uint rounded = (magnitude + 0xfffu + ((magnitude >> 13) & 1u)) & 0xffffe000u;
        if (rounded >= 0x47800000u) rounded = 0x7f800000u;
        return asfloat(sign | rounded);
    }
    if (exponent < 102u) return asfloat(sign);
    uint shift = 126u - exponent;
    uint significand = (magnitude & 0x7fffffu) | 0x800000u;
    uint quotient = significand >> shift;
    uint remainder = significand & ((1u << shift) - 1u);
    uint midpoint = 1u << (shift - 1u);
    quotient += remainder > midpoint || (remainder == midpoint && (quotient & 1u)) ? 1u : 0u;
    float result = float(quotient) * 5.960464477539063e-8;
    return asfloat(sign | asuint(result));
}

float4 roundColorHalf(float4 v)
{
    return float4(round_to_half_rte(v.r), round_to_half_rte(v.g),
                  round_to_half_rte(v.b), round_to_half_rte(v.a));
}

#endif
