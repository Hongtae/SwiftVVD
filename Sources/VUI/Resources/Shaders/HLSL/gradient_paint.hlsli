//
//  File: gradient_paint.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "color_transfer.hlsli"
#include "gradient_color.hlsli"
[[vk::binding(0, 0)]] ByteAddressBuffer stops;
[[vk::binding(1, 0)]] StructuredBuffer<uint> noiseSamples;

float4 unpackColor(uint2 v) { return f16tof32(uint4(v.x, v.x >> 16, v.y, v.y >> 16)); }
float4 mixColor(float4 a, float4 b, float t) { return halfColor(mad(b, t, halfColor(mad(-a, t, a)))); }
float fraction(float v) {
    if ((asuint(v) & 0x7fffffffu) >= 0x7f800000u) return f16tof32(0x3bff);
    return min(halfColor(frac(v)), f16tof32(0x3bff));
}

float gradientValue(float2 p, uint kind) {
    // Narrow the coordinate before selecting the repeat or mirror interval.
    // Truncation near an integer can select the opposite end of a repeated gradient.
    if (kind < 3) return round_to_half_rte(p.x);
    if (kind < 6) return round_to_half_rte(mad(sqrt(dot(p, p)), paint.parameter0, paint.parameter1));
    float signedY = asfloat((asuint(p.x) & 0x80000000) | (asuint(p.y) & 0x7fffffff));
    float ratio = (p.x - signedY) / max(0.0001, abs(p.x) + abs(p.y));
    float square = ratio * ratio;
    float v = mad(square, -0.012341007590293884, 0.08661587536334991);
    v = mad(v, square, -0.282274454832077);
    v = mad(v, square, 0.9929561018943787);
    float angle = mad(v, ratio, p.x < 0 ? -2.356194496154785 : -0.7853981852531433);
    if (!(p.y < 0)) angle = -angle;
    if (angle < paint.parameter1) angle += 6.2831854820251465;
    return halfColor(saturate(mad(angle, 0.15915493667125702, paint.parameter0)));
}
float4 gradientColor(float value, uint fill) {
    uint kind = (fill >> 3) & 15;
    if (kind != 6) {
        uint wrap = kind % 3;
        if (wrap == 2) {
            value = halfColor(fraction(halfColor(value * 0.5)) * 2);
            if (value > 1) value = halfColor(2 - value);
        } else if (wrap == 1) value = fraction(value);
        else value = saturate(value);
    }
    uint mode = (fill >> 7) & 3;
    uint intervals = paint.palette >> 16;
    float4 color;
    if (mode == 0) {
        color = mixColor(unpackColor(uint2(paint.color0, paint.color1)),
            unpackColor(uint2(paint.color2, paint.color3)), value);
    } else if (mode == 3) {
        // The interval and its fraction come from the same Half product.
        // A midpoint rounded up to an integer selects the next stop at zero.
        float position = round_to_half_rte(saturate(value) * f16tof32(paint.palette));
        uint index = uint(position);
        color = mixColor(unpackColor(stops.Load2(index * 8)),
            unpackColor(stops.Load2((index + 1) * 8)), fraction(position));
    } else {
        uint index = 0;
        if (mode == 2) {
            uint count = intervals;
            while (count > 1) {
                uint halfCount = count >> 1;
                uint word = stops.Load((index + halfCount) * 16);
                float t = halfColor(mad(value, f16tof32(word), f16tof32(word >> 16)));
                if (t > 0) { index += halfCount; count -= halfCount; }
                else count = halfCount;
            }
        } else {
            while (index + 1 < intervals) {
                uint word = stops.Load(index * 16);
                float t = saturate(halfColor(mad(value, f16tof32(word), f16tof32(word >> 16))));
                if (t < 1) break;
                ++index;
            }
        }
        uint coefficients = stops.Load(index * 16);
        float t = saturate(halfColor(mad(value, f16tof32(coefficients), f16tof32(coefficients >> 16))));
        color = mixColor(unpackColor(stops.Load2(index * 16 + 8)),
            unpackColor(stops.Load2((index + 1) * 16 + 8)), t);
    }
    if ((fill & 1) != 0) {
        bool opaque = (fill & 2) != 0;
        if (!opaque) {
            if (!(color.a > f16tof32(0x1419))) return 0;
            color.rgb = halfColor(color.rgb / color.a);
        }
        if ((fill & 4) != 0) {
            float3 cubed = halfColor(color.rgb * halfColor(color.rgb * color.rgb));
            float3 result = halfColor(cubed.y * f16tof32(uint3(0xc29e, 0x4138, 0xb9a1)));
            result = halfColor(mad(cubed.x, f16tof32(uint3(0x4414, 0xbd13, 0x9c4c)), result));
            color.rgb = halfColor(mad(cubed.z, f16tof32(uint3(0x3364, 0xb576, 0x3ed5)), result));
        }
        uint3 bins = f32tof16(abs(color.rgb)) >> 3;
        float3 midpoint = f16tof32((bins << 3) | 4);
        float3 encoded = halfColor(linearToSrgb(midpoint));
        encoded = float3(bins.x == 0 ? 0 : bins.x == 1920 ? 1 : encoded.x,
            bins.y == 0 ? 0 : bins.y == 1920 ? 1 : encoded.y,
            bins.z == 0 ? 0 : bins.z == 1920 ? 1 : encoded.z);
        color.rgb = sign(color.rgb) * encoded;
        if (!opaque) color.rgb = halfColor(color.rgb * color.a);
    }
    return color;
}
