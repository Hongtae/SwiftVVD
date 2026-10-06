//
//  File: path_resolve.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

struct PathResolveFlags {
    uint even_odd;
    uint inverse;
    float alpha;
};
[[vk::push_constant]] ConstantBuffer<PathResolveFlags> flags;
[[vk::binding(0, 0)]] Texture2D<float2> accumulator;

float path_resolve(float4 position : SV_Position) : SV_Target0 {
    float value = abs(accumulator.Load(int3(int2(position.xy), 0)).y);
    if (flags.even_odd != 0) {
        float fraction = frac(value);
        value = uint(value - fraction) & 1 ? 1 - fraction : fraction;
    } else {
        value = saturate(value);
    }
    if (flags.inverse != 0) value = 1 - value;
    value = f16tof32(f32tof16(value));
    return f16tof32(f32tof16(value * flags.alpha));
}
