//
//  File: half_fma.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef HALF_FMA_INCLUDED
#define HALF_FMA_INCLUDED

#include "float_fma.hlsli"

// Operands are binary16 values carried in Float32. Preserve their fused result
// through direct binary16 rounding, including normal/subnormal halfway cases.
uint roundFusedHalfMultiplyAddBits(uint a, uint b, uint c)
{
    uint absA = a & 0x7fffffffu;
    uint absB = b & 0x7fffffffu;
    uint absC = c & 0x7fffffffu;
    if (absA > 0x7f800000u) return a | 0x00400000u;
    if (absB > 0x7f800000u) return b | 0x00400000u;
    if (absC > 0x7f800000u) return c | 0x00400000u;
    uint sign = (a ^ b) & 0x80000000u;
    uint signC = c & 0x80000000u;
    if (absA == 0x7f800000u || absB == 0x7f800000u)
    {
        if (absA == 0u || absB == 0u || (absC == 0x7f800000u && sign != signC))
            return 0x7fc00000u;
        return sign | 0x7f800000u;
    }
    if (absC == 0x7f800000u) return c;
    if (absA == 0u || absB == 0u)
        return absC != 0u ? c : (sign == signC ? sign : 0u);

    uint sigA = absA & 0x007fffffu;
    uint sigB = absB & 0x007fffffu;
    uint sigC = absC & 0x007fffffu;
    int expA = int(absA >> 23u) - 127;
    int expB = int(absB >> 23u) - 127;
    int expC = int(absC >> 23u) - 127;
    if (absA >= 0x00800000u) sigA |= 0x00800000u;
    else
    {
        uint shift = 23u - uint(firstbithigh(sigA));
        sigA <<= shift;
        expA = -126 - int(shift);
    }
    if (absB >= 0x00800000u) sigB |= 0x00800000u;
    else
    {
        uint shift = 23u - uint(firstbithigh(sigB));
        sigB <<= shift;
        expB = -126 - int(shift);
    }
    if (absC >= 0x00800000u) sigC |= 0x00800000u;
    else if (absC != 0u)
    {
        uint shift = 23u - uint(firstbithigh(sigC));
        sigC <<= shift;
        expC = -126 - int(shift);
    }

    uint2 product = fmaMultiplySignificands(sigA, sigB);
    bool highProduct = (product.y & 0x00008000u) != 0u;
    int exponent = expA + expB + int(highProduct);
    // The exact product's leading bit sits at bit62, leaving bit63 for carry.
    uint2 magnitude = fmaShiftLeft(product, highProduct ? 15u : 16u);
    if (absC != 0u)
    {
        uint2 addend = uint2(0u, sigC << 7u);
        int commonExponent = max(exponent, expC);
        magnitude = fmaShiftRightJam(magnitude, uint(commonExponent - exponent));
        addend = fmaShiftRightJam(addend, uint(commonExponent - expC));
        exponent = commonExponent;
        if (sign == signC) magnitude = fmaAddWords(magnitude, addend);
        else if (magnitude.y > addend.y || (magnitude.y == addend.y && magnitude.x >= addend.x))
            magnitude = fmaSubtractWords(magnitude, addend);
        else
        {
            magnitude = fmaSubtractWords(addend, magnitude);
            sign = signC;
        }
    }
    if (all(magnitude == 0u)) return 0u;
    int leading = magnitude.y != 0u ? 32 + int(firstbithigh(magnitude.y)) : int(firstbithigh(magnitude.x));
    if (leading > 62)
    {
        magnitude = fmaShiftRightJam(magnitude, uint(leading - 62));
        exponent += leading - 62;
    }
    else if (leading < 62)
    {
        magnitude = fmaShiftLeft(magnitude, uint(62 - leading));
        exponent -= 62 - leading;
    }
    if (exponent < -14)
    {
        magnitude = fmaShiftRightJam(magnitude, uint(-14 - exponent));
        exponent = -14;
    }
    // Round directly to11 significand bits; no intermediate binary32 result.
    uint result = magnitude.y >> 20u;
    bool guard = (magnitude.y & 0x00080000u) != 0u;
    bool sticky = (magnitude.y & 0x0007ffffu) != 0u || magnitude.x != 0u;
    result += uint(guard && (sticky || (result & 1u) != 0u));
    if (result >= 0x800u)
    {
        result >>= 1u;
        exponent += 1;
    }
    if (exponent > 15) return sign | 0x7f800000u;
    if (result == 0u) return sign;
    if (result >= 0x400u)
        return sign | (uint(exponent + 127) << 23u) | ((result & 0x3ffu) << 13u);
    uint subnormalLeading = uint(firstbithigh(result));
    return sign | ((subnormalLeading + 103u) << 23u) | ((result << (23u - subnormalLeading)) & 0x007fffffu);
}

float roundFusedHalfMultiplyAdd(float a, float b, float c)
{
    return asfloat(roundFusedHalfMultiplyAddBits(asuint(a), asuint(b), asuint(c)));
}

#endif
