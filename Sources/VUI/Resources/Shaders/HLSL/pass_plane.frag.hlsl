//
//  File: pass_plane.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef PRIMITIVE_OUTPUT_TYPE
#define PRIMITIVE_OUTPUT_TYPE float4
#endif

struct Paint
{
    float4 color;
};

[[vk::push_constant]] ConstantBuffer<Paint> paint;

PRIMITIVE_OUTPUT_TYPE pass_plane() : SV_Target0
{
    return PRIMITIVE_OUTPUT_TYPE(paint.color);
}
