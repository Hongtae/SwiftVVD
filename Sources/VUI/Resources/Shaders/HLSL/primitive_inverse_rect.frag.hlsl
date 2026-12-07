//
//  File: primitive_inverse_rect.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "half_rounding.hlsli"
#include "primitive_distance.hlsli"

#ifndef PRIMITIVE_OUTPUT_TYPE
#define PRIMITIVE_OUTPUT_TYPE float4
#endif

struct FragmentInput
{
    float4 position : SV_Position;
    [[vk::location(0)]] nointerpolation float2 origin : TEXCOORD0;
    [[vk::location(1)]] nointerpolation float4 gradients : COLOR0;
};

struct Constants
{
    float2 edges;
    float2 sampleOrigin;
    float4 color;
};

[[vk::push_constant]] ConstantBuffer<Constants> constants;

PRIMITIVE_OUTPUT_TYPE primitive_inverse_rect(FragmentInput input) : SV_Target0
{
    float2 pixel = input.position.xy - constants.sampleOrigin;
    float2 local = mad(input.gradients.zw, pixel.y,
                       mad(input.gradients.xy, pixel.x, input.origin));
    float distance = primitiveDistance(2, local, constants.edges, 0.0);
    float threshold = round_to_half_rte(round_to_half_rte(fwidth(distance)) * 0.5);
    float coverage = distance < threshold ? 0.0 : 1.0;
    return PRIMITIVE_OUTPUT_TYPE(constants.color * coverage);
}
