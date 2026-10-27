//
//  File: layer_image_masked_layer.rte16.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define LAYER_IMAGE_MASKED
#define COLOR_OUTPUT SV_Target2
#define layer_image layer_image_masked_layer
#include "layer_image.rte16.p16c.frag.hlsl"
