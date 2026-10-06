//
//  File: clip_image_inverse.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "image.hlsli"

struct Constants
{
    float2 edges;
    float opacity;
};
[[vk::push_constant]] ConstantBuffer<Constants> constants;

float roundHalf(float value) { return f16tof32(f32tof16(value) & 0xffffu); }

float4 clip_image_inverse(FragmentInput input) : SV_Target0
{
    float2 q = abs(input.textureCoordinate) - constants.edges;
    float distance = max(q.x, q.y);
    float width = roundHalf(roundHalf(fwidth(distance)) * 0.5);
    float coverage = distance < width ? 1.0 : 0.0;
    float alpha = roundHalf(sampleImage(input.color.xy).a);
    alpha = roundHalf(alpha * constants.opacity);
    return roundHalf(1.0 - roundHalf(alpha * coverage)).xxxx;
}
