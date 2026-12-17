//
//  File: srgb8_transport.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef SRGB8_TRANSPORT_HLSLI
#define SRGB8_TRANSPORT_HLSLI

#include "color_transfer.hlsli"
#ifndef SRGB_TRANSPORT_BINDING
#define SRGB_TRANSPORT_BINDING 1
#endif
#ifndef SRGB_TRANSPORT_SET
#define SRGB_TRANSPORT_SET 0
#endif
[[vk::binding(SRGB_TRANSPORT_BINDING, SRGB_TRANSPORT_SET)]] ByteAddressBuffer srgbTransport;

uint srgb12Code(uint encoded)
{
    uint packed = srgbTransport.Load((encoded & ~1u) * 2u);
    return (packed >> ((encoded & 1u) * 16u)) & 4095u;
}

uint3 srgb12Codes(float3 sampled)
{
    uint3 encoded = uint3(round(saturate(linearToSrgb(sampled)) * 255.0));
    return uint3(srgb12Code(encoded.r), srgb12Code(encoded.g), srgb12Code(encoded.b));
}

uint srgb12HalfBits(uint value)
{
    if (value == 0u) return 0u;
    if (value >= 4095u) return 0x3c00u;
    uint high = firstbithigh(value);
    uint numerator = value << (22u - high);
    // The odd denominator has no Half ties. Integer division keeps the exact
    // normalization boundary independent of reciprocal approximation.
    uint significand = numerator / 4095u + (numerator % 4095u >= 2048u ? 1u : 0u);
    return ((high + 2u) << 10u) + significand;
}

float3 srgb12Half(uint3 value)
{
    return f16tof32(uint3(srgb12HalfBits(value.r), srgb12HalfBits(value.g), srgb12HalfBits(value.b)));
}

uint srgb8Code(uint value)
{
    uint packed = srgbTransport.Load(512u + (value & ~3u));
    return (packed >> ((value & 3u) * 8u)) & 255u;
}

float3 srgb8Store(float3 value)
{
    uint3 code = uint3(round(saturate(value) * 4095.0));
    float3 encoded = float3(srgb8Code(code.r), srgb8Code(code.g), srgb8Code(code.b)) / 255.0;
    // Select a storage-bucket center. The attachment still receives linear
    // values and performs its required sRGB conversion.
    return srgbToLinear(encoded);
}

#endif
