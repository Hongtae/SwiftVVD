//
//  File: draw_image_quadratic.wout.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "image.hlsli"
#include "image_quadratic.hlsli"

struct Constants
{
    float4 samplingBounds;
    uint samplingFlags;
};

[[vk::push_constant]] ConstantBuffer<Constants> constants;

half4 draw_image_quadratic(FragmentInput input) : SV_Target0
{
    uint width, height;
    imageTexture.GetDimensions(width, height);
    return reconstructQuadraticImage(input.textureCoordinate, float2(width, height), constants.samplingBounds,
                                     false, (constants.samplingFlags & 128u) != 0) * half4(input.color);
}
