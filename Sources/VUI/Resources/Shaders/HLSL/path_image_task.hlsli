//
//  File: path_image_task.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

struct PathImage {
    float4 axes;
    float2 origin;
    float depth;
    float coverage0; float coverage1;
    float m00; float m01; float m10; float m11; float m20; float m21;
    uint tint0; uint tint1;
    float windowX; float windowY; float windowWidth; float windowHeight;
    uint unused0; uint unused1; uint unused2; uint unused3;
    uint unused4; uint unused5; uint unused6; uint unused7;
    uint imageFlags;
    uint state;
#ifdef IMAGE_BLEND
    uint blendState;
#endif
};
[[vk::push_constant]] ConstantBuffer<PathImage> paint;
struct ImageInput {
    float4 position : SV_Position;
    [[vk::location(0)]] float2 coordinate : TEXCOORD0;
};
