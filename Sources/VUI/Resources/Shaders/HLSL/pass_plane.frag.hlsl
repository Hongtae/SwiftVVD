//
//  File: pass_plane.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

struct Paint
{
    float4 color;
};

[[vk::push_constant]] ConstantBuffer<Paint> paint;

float4 pass_plane() : SV_Target0
{
    return paint.color;
}
