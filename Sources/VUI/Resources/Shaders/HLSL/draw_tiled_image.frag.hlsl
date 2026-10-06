//
//  File: draw_tiled_image.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "image.hlsli"

struct Constants
{
    float4 sourceRect;
    float4 tint;
    uint isMask;
};

[[vk::push_constant]] ConstantBuffer<Constants> constants;

float4 draw_tiled_image(FragmentInput input) : SV_Target0
{
    float2 uv = constants.sourceRect.xy +
        frac((input.textureCoordinate - constants.sourceRect.xy) / constants.sourceRect.zw) *
        constants.sourceRect.zw;
    if (any(constants.sourceRect.zw == 0))
        uv = 0;
    float4 color = sampleImage(uv);
    return constants.isMask ? color.a * constants.tint : color;
}
