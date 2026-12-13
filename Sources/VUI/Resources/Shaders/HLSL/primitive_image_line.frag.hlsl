//
//  File: primitive_image_line.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "primitive_distance.hlsli"
#ifdef CAPSULE_ROWS
#include "half_rounding.hlsli"
[[vk::binding(0, 1)]] StructuredBuffer<float> capsulePlane;
#endif

struct FragmentInput {
    [[vk::location(0)]] noperspective float2 coordinate : TEXCOORD0;
    [[vk::location(1)]] noperspective float2 primitivePosition : TEXCOORD1;
};
[[vk::combinedImageSampler]] [[vk::binding(0, 0)]] Texture2D<float4> imageTexture;
[[vk::combinedImageSampler]] [[vk::binding(0, 0)]] SamplerState imageSampler;

struct Constants {
    float4 sourceRect;
    float4 tint;
    uint isMask;
    float2 edges;
    float cornerRadius0;
    float cornerRadius1;
    float cornerRadius2;
    float cornerRadius3;
    float alpha;
    uint kind;
    float trailingOffsetX;
    float trailingOffsetY;
    float centerScaleX;
    float centerScaleY;
    float centerOffsetX;
    float centerOffsetY;
    float orientationXX;
    float orientationXY;
    float orientationYX;
    float orientationYY;
    float orientationOffsetX;
    float orientationOffsetY;
    float2 paintOrigin;
};
[[vk::push_constant]] ConstantBuffer<Constants> constants;

float halfValue(float x) { return f16tof32(f32tof16(x) & 0xffffu); }
float4 halfValue(float4 x) { return f16tof32(f32tof16(x) & 0xffffu); }

float4 primitive_image_line(FragmentInput input, float4 position : SV_Position) : SV_Target0 {
    float shape = halfValue(constants.alpha);
    if (constants.kind == 11) {
        float2 footprint = fwidth(input.primitivePosition);
        float2 lower = max(mad(-footprint, 0.5, input.primitivePosition), -constants.edges);
        float2 upper = min(mad(footprint, 0.5, input.primitivePosition), constants.edges);
        float2 overlap = max(upper - lower, 0.0);
        float area = saturate((overlap.x * overlap.y) / (footprint.x * footprint.y));
        shape = halfValue(halfValue(area) * shape);
    } else if (constants.kind != 1) {
        float2 coordinate = input.primitivePosition;
#ifdef CAPSULE_ROWS
        // The round cap uses only radius zero. The next two words bound
        // the prepared transverse samples, including derivative helpers.
        uint row = uint(clamp(position.y - constants.cornerRadius1, 0, constants.cornerRadius2));
        coordinate.y = capsulePlane[row];
#endif
        float distance = primitiveDistance(constants.kind, coordinate, constants.edges,
            float4(constants.cornerRadius0, constants.cornerRadius1,
                   constants.cornerRadius2, constants.cornerRadius3));
#ifdef CAPSULE_ROWS
        float threshold = round_to_half_rte(round_to_half_rte(fwidth(distance)) * 0.5);
#else
        float threshold = halfValue(halfValue(fwidth(distance)) * 0.5);
#endif
        float coverage;
        if ((constants.isMask & 4) != 0) {
            float t = halfValue(saturate(halfValue(threshold - halfValue(distance)) /
                                        halfValue(threshold + threshold)));
            coverage = halfValue(halfValue(t * t) * halfValue(mad(t, -2.0, 3.0)));
        } else {
            coverage = distance < threshold ? 1.0 : 0.0;
        }
        shape = halfValue(shape * coverage);
    }
    bool isOrdinaryImage = (constants.isMask & 2) != 0;
    float2 uv = isOrdinaryImage ? input.coordinate
        : mad(frac(input.coordinate), constants.sourceRect.zw, constants.sourceRect.xy);
    if ((constants.isMask & 8) != 0) {
        if ((constants.isMask & 64) != 0) uv = position.xy - constants.paintOrigin;
        uv = mad(uv.x, float2(constants.orientationXX, constants.orientationXY),
                 mad(uv.y, float2(constants.orientationYX, constants.orientationYY),
                     float2(constants.orientationOffsetX, constants.orientationOffsetY)));
        float2 coordinate = uv;
        uint mode = (constants.isMask >> 4) & 3;
        if (mode == 2) {
            uv = frac(uv);
        } else if (mode != 3) {
            float2 first = constants.sourceRect.xy;
            float2 last = constants.sourceRect.zw;
            float2 scale = float2(constants.centerScaleX, constants.centerScaleY);
            float2 offset = float2(constants.centerOffsetX, constants.centerOffsetY);
            float2 center = mode == 1 ? uv + scale * trunc((uv - first) * offset)
                : mad(uv, scale, offset);
            float2 trailing = float2(constants.trailingOffsetX, constants.trailingOffsetY);
            uv = select(uv < last, center, uv + trailing);
            uv = select(coordinate < first, coordinate, uv);
        }
    }
    float4 paint = halfValue(imageTexture.SampleBias(imageSampler, uv, -0.25));
    if ((constants.isMask & 1) != 0) {
        if (isOrdinaryImage) paint = paint.aaaa;
        paint = halfValue(paint * halfValue(constants.tint));
    }
    return halfValue(paint * shape);
}
