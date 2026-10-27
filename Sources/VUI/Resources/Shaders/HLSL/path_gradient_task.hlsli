//
//  File: path_gradient_task.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

struct PathGradient {
    float4 axes;
    float2 origin;
    float depth;
    float coverage0;
    float coverage1;
    float m00; float m01; float m10; float m11; float m20; float m21;
    float parameter0; float parameter1; float parameter2;
    uint color0; uint color1; uint color2; uint color3; uint palette;
    uint state;
#ifdef GRADIENT_BLEND
    uint blendFunction;
    uint flags;
#endif
};
[[vk::push_constant]] ConstantBuffer<PathGradient> paint;
struct GradientInput {
    float4 position : SV_Position;
    [[vk::location(0)]] float2 coordinate : TEXCOORD0;
};
