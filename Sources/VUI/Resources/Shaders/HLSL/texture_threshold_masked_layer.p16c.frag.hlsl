//
//  File: texture_threshold_masked_layer.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define TEXTURE_THRESHOLD_MASKED
#define COLOR_OUTPUT SV_Target2
#define texture_threshold texture_threshold_masked_layer
#include "texture_threshold.p16c.frag.hlsl"
