//
//  File: blend_color_dodge.wout.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "blend.hlsli"
#define BLEND_VALUE half
#define BLEND_VALUE3 half3
#define BLEND_VALUE4 half4
#include "blend_functions.hlsli"

half4 blend_color_dodge(FragmentInput input) : SV_Target0
{
    return compose_color_dodge(half4(sampleSource(input.textureCoordinate)) * half4(input.color),
        half4(sampleDestination(input.textureCoordinate)));
}
