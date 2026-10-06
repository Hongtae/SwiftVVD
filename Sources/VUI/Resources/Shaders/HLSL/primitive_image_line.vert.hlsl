//
//  File: primitive_image_line.vert.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

struct VertexInput {
    [[vk::location(0)]] float2 position : POSITION0;
    [[vk::location(1)]] float2 coordinate : TEXCOORD0;
    [[vk::location(2)]] float2 primitivePosition : TEXCOORD1;
};
struct VertexOutput {
    float4 position : SV_Position;
    [[vk::location(0)]] noperspective float2 coordinate : TEXCOORD0;
    [[vk::location(1)]] noperspective float2 primitivePosition : TEXCOORD1;
};

VertexOutput primitive_image_line(VertexInput input) {
    VertexOutput output;
    output.position = float4(input.position, 0, 1);
    output.coordinate = input.coordinate;
    output.primitivePosition = input.primitivePosition;
    return output;
}
