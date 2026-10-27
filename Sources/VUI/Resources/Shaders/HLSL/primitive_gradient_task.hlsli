//
//  File: primitive_gradient_task.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

struct PrimitiveGradient {
    float4 axes;
    float2 origin;
    float2 edges;
    float4 radii;
    float4 insets;
    float unitWidth;
    float depth;
    float strokeRadius;
    uint distance;
    uint alpha;
    float m00; float m01; float m10; float m11; float m20; float m21;
    float parameter0; float parameter1; float parameter2;
    uint color0; uint color1; uint color2; uint color3; uint palette;
    uint state;
    uint blendState;
    float viewportX; float viewportY; float viewportWidth; float viewportHeight;
    float rasterWidth; float rasterHeight;
};
[[vk::push_constant]] ConstantBuffer<PrimitiveGradient> paint;
struct GradientInput {
    float4 position : SV_Position;
    [[vk::location(0)]] float2 coordinate : TEXCOORD0;
    [[vk::location(1)]] noperspective float2 primitivePosition : TEXCOORD1;
};
