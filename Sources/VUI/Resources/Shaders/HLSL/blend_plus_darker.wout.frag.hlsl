//
//  File: blend_plus_darker.wout.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "blend.hlsli"
#define BLEND_VALUE half
#define BLEND_VALUE3 half3
#define BLEND_VALUE4 half4
#include "blend_functions.hlsli"

half4 blend_plus_darker(FragmentInput input) : SV_Target0
{
    return compose_plus_darker(half4(sampleSource(input.textureCoordinate)) * half4(input.color),
        half4(sampleDestination(input.textureCoordinate)));
}
