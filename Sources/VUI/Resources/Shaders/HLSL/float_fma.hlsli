//
//  File: float_fma.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef FLOAT_FMA_INCLUDED
#define FLOAT_FMA_INCLUDED

// Little-endian two-word unsigned arithmetic keeps the implementation free
// of optional 64-bit shader arithmetic and floating-point contraction.
uint2 fmaShiftRightJam(uint2 value, uint distance)
{
    if (distance == 0u) return value;
    if (distance < 32u)
        return uint2((value.x >> distance) | (value.y << (32u - distance)) |
                     uint((value.x << (32u - distance)) != 0u), value.y >> distance);
    if (distance == 32u) return uint2(value.y | uint(value.x != 0u), 0u);
    if (distance < 64u)
        return uint2((value.y >> (distance - 32u)) |
                     uint(value.x != 0u || (value.y << (64u - distance)) != 0u), 0u);
    return uint2(uint(any(value != 0u)), 0u);
}

uint2 fmaShiftLeft(uint2 value, uint distance)
{
    if (distance == 0u) return value;
    if (distance < 32u)
        return uint2(value.x << distance, (value.y << distance) | (value.x >> (32u - distance)));
    return uint2(0u, value.x << (distance - 32u));
}

uint2 fmaAddWords(uint2 a, uint2 b)
{
    uint low = a.x + b.x;
    return uint2(low, a.y + b.y + uint(low < a.x));
}

uint2 fmaSubtractWords(uint2 a, uint2 b)
{
    return uint2(a.x - b.x, a.y - b.y - uint(a.x < b.x));
}

uint2 fmaMultiplySignificands(uint a, uint b)
{
    uint p0 = (a & 0xffffu) * (b & 0xffffu);
    uint p1 = (a >> 16u) * (b & 0xffffu);
    uint p2 = (a & 0xffffu) * (b >> 16u);
    uint middle = (p0 >> 16u) + (p1 & 0xffffu) + (p2 & 0xffffu);
    return uint2((p0 & 0xffffu) | (middle << 16u),
                 (a >> 16u) * (b >> 16u) + (p1 >> 16u) + (p2 >> 16u) + (middle >> 16u));
}

uint roundFusedMultiplyAddBits(uint a, uint b, uint c)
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
    if (exponent < -126)
    {
        magnitude = fmaShiftRightJam(magnitude, uint(-126 - exponent));
        exponent = -126;
    }
    // Retain 24 significand bits; bit38 is guard and the lower38 bits are sticky.
    uint result = magnitude.y >> 7u;
    bool guard = (magnitude.y & 0x40u) != 0u;
    bool sticky = (magnitude.y & 0x3fu) != 0u || magnitude.x != 0u;
    result += uint(guard && (sticky || (result & 1u) != 0u));
    if (result >= 0x01000000u)
    {
        result >>= 1u;
        exponent += 1;
    }
    if (exponent > 127) return sign | 0x7f800000u;
    uint field = result >= 0x00800000u ? uint(exponent + 127) : 0u;
    return sign | (field << 23u) | (result & 0x007fffffu);
}

float roundFusedMultiplyAdd(float a, float b, float c)
{
    return asfloat(roundFusedMultiplyAddBits(asuint(a), asuint(b), asuint(c)));
}

float2 roundFusedMultiplyAdd(float2 a, float2 b, float2 c)
{
    return float2(roundFusedMultiplyAdd(a.x, b.x, c.x), roundFusedMultiplyAdd(a.y, b.y, c.y));
}

#endif
