//
//  File: inline_threshold.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef COLOR_OUTPUT
#define COLOR_OUTPUT SV_Target2
#endif
#ifndef COLOR_ATTACHMENT
#define COLOR_ATTACHMENT 2
#endif

[[vk::input_attachment_index(COLOR_ATTACHMENT)]] [[vk::binding(7, 0)]] SubpassInput<float4> layerInput;
[[vk::binding(0, 0)]] StructuredBuffer<uint4> tileCoverage;

struct Constants {
    float4 color;
    float scale;
    float bias;
    uint unbounded;
    uint channels;
    uint4 bounds;
    uint4 tiles;
};

[[vk::push_constant]] ConstantBuffer<Constants> constants;

float halfValue(float value) {
    return f16tof32(f32tof16(value) & 0xffffu);
}

float thresholdValue(float alpha) {
    return halfValue(mad(halfValue(alpha), constants.scale, constants.bias));
}

float thresholdCoverage(float value, float x, float y) {
    float width = max(halfValue(abs(x - value) + abs(y - value)), f16tof32(0x1419));
    float reciprocal = halfValue(1.0 / width);
    float coverage = saturate(halfValue(mad(value, reciprocal, 0.5)));
    if (constants.unbounded == 0) {
        float upper = saturate(halfValue(mad(halfValue(value - 1.0), reciprocal, 0.5)));
        coverage = halfValue(mad(upper, -coverage, coverage));
    }
    return coverage;
}

bool inside(uint2 pixel) {
    return all(pixel >= constants.bounds.xy) &&
           all(pixel - constants.bounds.xy < constants.bounds.zw);
}

bool earlierTriangle(uint2 pixel) {
    int2 center = int2(2 * (pixel - constants.bounds.xy) + 1);
    return center.x * int(constants.bounds.w) >= center.y * int(constants.bounds.z);
}

bool separateReads(uint2 pixel) {
    uint2 tile = pixel / 32 - constants.tiles.xy;
    uint4 coverage = tileCoverage[tile.y * constants.tiles.z + tile.x];
    if (coverage.x == 0) {
        return false;
    }
    int relativeBand = int(pixel.y / 4) - int(coverage.x - 1);
    uint column = pixel.x / 4 & 7;
    uint rowOffset = (pixel.y & 2) == 0 ? 0 : 8;
    bool earlier = relativeBand < -1 ||
        (relativeBand == -1 && ((coverage.y >> column) & 1) != 0) ||
        (relativeBand == 0 && ((coverage.z >> (column + rowOffset)) & 1) != 0);
    return earlier == (coverage.w == 0);
}

float4 inline_threshold(float4 position : SV_Position) : COLOR_OUTPUT {
    uint2 pixel = uint2(position.xy);
    uint2 partnerX = pixel ^ uint2(1, 0);
    uint2 partnerY = pixel ^ uint2(0, 1);
    // One covering triangle gives every lane the pre-Threshold attachment.
    // Reconstruct its X/Y neighbors from the signed differences within that quad.
    float xSign = (pixel.x & 1) == 0 ? 1.0 : -1.0;
    float ySign = (pixel.y & 1) == 0 ? 1.0 : -1.0;
    bool covered = inside(pixel);
    float alphaCode = covered ? round(saturate(layerInput.SubpassLoad().a) * 255.0) : 0.0;
    float value = thresholdValue(alphaCode / 255.0);
    // Byte-valued differences recover the partner exactly before Half conversion.
    float x = thresholdValue((alphaCode + xSign * ddx_fine(alphaCode)) / 255.0);
    float y = thresholdValue((alphaCode + ySign * ddy_fine(alphaCode)) / 255.0);
    float ownCoverage = thresholdCoverage(value, x, y);
    // Only a later-triangle read can see the earlier triangle's stored alpha.
    float store = round(saturate(halfValue(constants.color.a * ownCoverage)) * 255.0);
    float storeX = thresholdValue((store + xSign * ddx_fine(store)) / 255.0);
    float storeY = thresholdValue((store + ySign * ddy_fine(store)) / 255.0);
    if (covered && !earlierTriangle(pixel)) {
        bool readsStoreX = inside(partnerX) && earlierTriangle(partnerX);
        bool readsStoreY = inside(partnerY) && earlierTriangle(partnerY);
        if ((readsStoreX || readsStoreY) && separateReads(pixel)) {
            x = readsStoreX ? storeX : x;
            y = readsStoreY ? storeY : y;
        }
    }
    float coverage = thresholdCoverage(value, x, y);
    return f16tof32(f32tof16(constants.color * coverage));
}
