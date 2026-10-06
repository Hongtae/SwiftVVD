//
//  File: filter_resolve_linear.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "image.hlsli"
#include "color_transfer.hlsli"

float4 filter_resolve_linear(FragmentInput input) : SV_Target0
{
    // Read the encoded view after the linear render target has quantized
    // color and alpha independently. Preserve color at the alpha endpoints.
    float4 source = f16tof32(f32tof16(sampleImage(input.textureCoordinate))) * input.color;
    if (source.a > f16tof32(0x1419) && source.a < f16tof32(0x3bfe))
        source.rgb = linearToSrgb(srgbToLinear(source.rgb) / source.a) * source.a;
    return source;
}
