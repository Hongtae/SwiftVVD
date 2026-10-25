//
//  File: path_coverage.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

struct PathCoverageGlobals {
    float4 axes;
    float2 origin;
    float depth;
    uint curve0;
    uint curve1;
    uint alpha;
    uint flags;
};
[[vk::push_constant]] ConstantBuffer<PathCoverageGlobals> globals;
[[vk::input_attachment_index(1)]] [[vk::binding(7, 0)]] SubpassInput<float2> accumulator;

float2 pathCoverage(out float depth) {
    float2 previous = accumulator.SubpassLoad();
    float winding = abs(previous.y);
    float shape = saturate(winding);
    if (globals.flags & 4) {
        float fraction = f16tof32(f32tof16(frac(winding)));
        float integral = f16tof32(f32tof16(winding - fraction));
        shape = uint(integral) & 1 ? f16tof32(f32tof16(1 - fraction)) : fraction;
    }
    float value = f16tof32(f32tof16(shape * f16tof32(globals.alpha)));
    if (globals.flags & 1) {
        value = f16tof32(f32tof16(1 - value));
    }
    depth = (globals.depth + (value < f16tof32(0x1419) ? 1 : 0)) * 0x1p-32;
    if (globals.flags & 2) {
        value = f16tof32(f32tof16(value * previous.x));
    }
    return float2(value, 0);
}
