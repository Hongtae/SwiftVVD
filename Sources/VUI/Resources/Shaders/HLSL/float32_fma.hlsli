//
//  File: float32_fma.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef FLOAT32_FMA_INCLUDED
#define FLOAT32_FMA_INCLUDED

// Little-endian pairs keep the exact 48-bit product without requiring Int64.
uint2 fma32_shift_right_jam(uint2 value, uint distance) {
    if (distance == 0) return value;
    if (distance < 32) {
        uint sticky = (value.x << (32 - distance)) != 0;
        return uint2((value.x >> distance) | (value.y << (32 - distance)) | sticky,
                     value.y >> distance);
    }
    if (distance == 32) return uint2(value.y | uint(value.x != 0), 0);
    if (distance < 64) {
        uint sticky = (value.x != 0) | ((value.y << (64 - distance)) != 0);
        return uint2((value.y >> (distance - 32)) | sticky, 0);
    }
    return uint2(uint(any(value != 0)), 0);
}

uint2 fma32_shift_left(uint2 value, uint distance) {
    if (distance == 0) return value;
    if (distance < 32) {
        return uint2(value.x << distance,
                     (value.y << distance) | (value.x >> (32 - distance)));
    }
    return uint2(0, value.x << (distance - 32));
}

void fma32_unpack(uint magnitude, out uint significand, out int exponent) {
    significand = magnitude & 0x7fffff;
    exponent = int(magnitude >> 23) - 127;
    if (magnitude >> 23) {
        significand |= 0x800000;
    } else {
        int distance = 23 - firstbithigh(significand);
        significand <<= distance;
        exponent = -126 - distance;
    }
}

float fma32_software(float a, float b, float c) {
    uint ua = asuint(a), ub = asuint(b), uc = asuint(c);
    uint aa = ua & 0x7fffffff, bb = ub & 0x7fffffff, cc = uc & 0x7fffffff;
    uint product_sign = (ua ^ ub) & 0x80000000;
    uint c_sign = uc & 0x80000000;
    if (aa > 0x7f800000 || bb > 0x7f800000 || cc > 0x7f800000) {
        return asfloat(0x7fc00000u);
    }
    if (aa == 0x7f800000 || bb == 0x7f800000) {
        if (aa == 0 || bb == 0 || (cc == 0x7f800000 && product_sign != c_sign)) {
            return asfloat(0x7fc00000u);
        }
        return asfloat(product_sign | 0x7f800000);
    }
    if (cc == 0x7f800000) return c;
    if (aa == 0 || bb == 0) return cc != 0 ? c : asfloat(product_sign & c_sign);

    uint sa, sb, sc = 0;
    int ea, eb, ec = 0;
    fma32_unpack(aa, sa, ea);
    fma32_unpack(bb, sb, eb);
    if (cc != 0) fma32_unpack(cc, sc, ec);
    uint low_product = (sa & 0xffff) * (sb & 0xffff);
    uint cross_product = (sa >> 16) * (sb & 0xffff) + (sa & 0xffff) * (sb >> 16);
    uint product_low = low_product + (cross_product << 16);
    uint2 product = uint2(product_low, (sa >> 16) * (sb >> 16) +
                         (cross_product >> 16) + uint(product_low < low_product));
    int top = (product.y & 0x8000) != 0 ? 47 : 46;
    int product_exponent = ea + eb + top - 46;
    product = fma32_shift_left(product, 62 - top);
    uint2 addend = uint2(0, sc << 7);
    int exponent = cc != 0 ? max(product_exponent, ec) : product_exponent;
    product = fma32_shift_right_jam(product, exponent - product_exponent);
    if (cc != 0) addend = fma32_shift_right_jam(addend, exponent - ec);

    uint2 magnitude;
    uint sign = product_sign;
    if (product_sign == c_sign) {
        magnitude.x = product.x + addend.x;
        magnitude.y = product.y + addend.y + uint(magnitude.x < product.x);
    } else {
        bool product_larger = product.y > addend.y ||
            (product.y == addend.y && product.x >= addend.x);
        uint2 large = product_larger ? product : addend;
        uint2 small = product_larger ? addend : product;
        magnitude.x = large.x - small.x;
        magnitude.y = large.y - small.y - uint(large.x < small.x);
        sign = product_larger ? product_sign : c_sign;
    }
    if (all(magnitude == 0)) return asfloat(0u);
    top = magnitude.y != 0 ? 32 + firstbithigh(magnitude.y) : firstbithigh(magnitude.x);
    exponent += top - 62;
    uint significand = top > 26
        ? fma32_shift_right_jam(magnitude, top - 26).x
        : fma32_shift_left(magnitude, 26 - top).x;
    if (exponent < -126) {
        significand = fma32_shift_right_jam(uint2(significand, 0), -126 - exponent).x;
        exponent = -126;
    }
    // Three low bits retain guard, round and sticky information. Round once.
    uint remainder = significand & 7;
    significand = (significand + 4) >> 3;
    if (remainder == 4) significand &= ~1u;
    if (significand >= 0x1000000) {
        significand >>= 1;
        exponent += 1;
    }
    if (exponent > 127) return asfloat(sign | 0x7f800000);
    uint biased_exponent = significand >= 0x800000 ? uint(exponent + 127) : 0;
    return asfloat(sign | (biased_exponent << 23) | (significand & 0x7fffff));
}

#ifdef USE_NATIVE_FMA32
[[vk::ext_extension("SPV_KHR_fma")]]
[[vk::ext_capability(6030)]]
[[vk::ext_instruction(4427)]]
float fma32_instruction(float a, float b, float c);
#endif

float fused_multiply_add(float a, float b, float c) {
#ifdef USE_NATIVE_FMA32
    uint aa = asuint(a) & 0x7fffffff;
    uint bb = asuint(b) & 0x7fffffff;
    uint cc = asuint(c) & 0x7fffffff;
    int product_exponent = int(aa >> 23) + int(bb >> 23) - 254;
    int c_exponent = cc == 0 ? product_exponent : int(cc >> 23) - 127;
    // Keep exceptional values and the underflow/overflow margins in integer
    // arithmetic. Even maximal cancellation in this range remains normal.
    if (aa >= 0x800000 && aa < 0x7f800000 &&
        bb >= 0x800000 && bb < 0x7f800000 &&
        (cc == 0 || (cc >= 0x800000 && cc < 0x7f800000)) &&
        product_exponent >= -78 && product_exponent <= 124 &&
        c_exponent >= -78 && c_exponent <= 125) {
        float result = fma32_instruction(a, b, c);
        return (asuint(result) & 0x7fffffff) == 0 ? asfloat(0u) : result;
    }
#endif
    return fma32_software(a, b, c);
}

#endif
