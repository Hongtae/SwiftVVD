//
//  File: custom_shader.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef VUI_CUSTOM_SHADER_H
#define VUI_CUSTOM_SHADER_H

// Scalar float4 push-constant fields named _color_* carry color arguments.
// They preserve the logical color type while transporting converted channels
// as four floats. Untagged float4 fields carry vector or rectangle arguments.
// Fixed raw-byte payload fields named _data_* carry a buffer argument in the
// module's inline transport; the logical parameter remains pointer/count.

// Declare one member named _drawingContext of this type in the push-constant
// block. It is populated by the drawing encoder, not a Shader.Argument.
struct DrawingContext
{
    float2 positionX;
    float2 positionY;
    float2 positionOrigin;
    float2 layerX;
    float2 layerY;
    float2 layerOrigin;
    float2 layerMinimum;
    float2 layerMaximum;
};

float4 shaderHalf(float4 value)
{
    return f16tof32(f32tof16(value));
}

float2 shaderHalf(float2 value)
{
    return f16tof32(f32tof16(value));
}

float shaderHalf(float value)
{
    return f16tof32(f32tof16(value));
}

float4 sampleLayer(DrawingContext context, Texture2D<float4> texture,
                   SamplerState sampler, float2 position)
{
    float2 uv = mad(position.x, context.layerX,
                    mad(position.y, context.layerY, context.layerOrigin));
    uv = clamp(uv, context.layerMinimum, context.layerMaximum);
    return shaderHalf(texture.Sample(sampler, uv));
}

#endif
