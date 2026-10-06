//
//  File: blend_destination_atop.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "blend.hlsli"

[[vk::combinedImageSampler]] [[vk::binding(0, 1)]] Texture2D<float4> coverageTexture;
[[vk::combinedImageSampler]] [[vk::binding(0, 1)]] SamplerState coverageSampler;

float4 blend(float4 src, float4 dst) {
    return src * (1 - dst.a) + dst * src.a;
}

float4 blend_destination_atop(FragmentInput input) : SV_Target0
{
    float4 outFragColor;
    float4 src = sampleSource(input.textureCoordinate);
    float4 dst = sampleDestination(input.textureCoordinate);

    float coverage = coverageTexture.Sample(coverageSampler, input.textureCoordinate).r;
    // Source already includes geometry and clip coverage. Preserve the part
    // of the destination outside this operation independently of source alpha.
    outFragColor = blend(src * input.color, dst) + dst * (1.0 - coverage);
    return outFragColor;
}
