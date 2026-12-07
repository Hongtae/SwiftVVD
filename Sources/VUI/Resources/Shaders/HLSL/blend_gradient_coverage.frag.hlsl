//
//  File: blend_gradient_coverage.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "blend.hlsli"
#define BLEND_VALUE half
#define BLEND_VALUE3 half3
#define BLEND_VALUE4 half4
#include "blend_functions.hlsli"

[[vk::combinedImageSampler]] [[vk::binding(0, 1)]] Texture2D<float4> coverageTexture;
[[vk::combinedImageSampler]] [[vk::binding(0, 1)]] SamplerState coverageSampler;
struct ColorInfo { uint extendedRange; };
[[vk::binding(1, 1)]] ConstantBuffer<ColorInfo> frameColorInfo;

struct GradientFragmentInput
{
    [[vk::location(0)]] float2 textureCoordinate : TEXCOORD0;
    [[vk::location(1)]] float4 color : COLOR0;
    float4 position : SV_Position;
};

float4 blend_gradient_coverage(GradientFragmentInput input) : SV_Target0
{
    half4 src = half4(sampleSource(input.textureCoordinate));
    half4 dst = half4(sampleDestination(input.textureCoordinate));
    // A full-size mask already stores the coverage for this device pixel.
    float sampleCoverage = input.color.a != 0.0
        ? coverageTexture.Load(int3(int2(input.position.xy), 0)).r
        : coverageTexture.Sample(coverageSampler, input.textureCoordinate).r;
    half coverage = half(sampleCoverage);
    bool normalizes = input.color.b != 0 || (input.color.r != 0 && frameColorInfo.extendedRange == 0);
    float4 result;
    if (input.color.g == 0)
    {
        half4 covered = src * coverage;
        // Normalized fixed-function receiving clamps the covered source
        // before source-over, including negative filtered gradient colors.
        if (normalizes)
            covered = saturate(covered);
        result = float4(covered) + float4(dst) * (1.0 - float(covered.a));
    }
    else
    {
        half4 blended = src;
        switch (int(input.color.g))
        {
            case 6: blended = compose_color_dodge(src, dst); break;
            case 7: blended = compose_color_burn(src, dst); break;
            case 12: blended = compose_hue(src, dst); break;
            case 26: blended = compose_plus_darker(src, dst); break;
        }
        result = float4(lerp(dst, blended, coverage));
    }
    // Working storage can be floating while each receiving draw still owns
    // an SDR export. Later paint must consume that exported destination.
    if (normalizes)
        result = round(saturate(result) * 255.0) / 255.0;
    return result;
}
