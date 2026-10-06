//
//  File: draw_resizable_image.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "image.hlsli"
#include "image_mapping.hlsli"

float4 draw_resizable_image(FragmentInput input) : SV_Target0
{
    float4 color = sampleImage(imageCoordinate(input.textureCoordinate));
    return constants.usesImageAlpha ? color.a * input.color : color * input.color;
}
