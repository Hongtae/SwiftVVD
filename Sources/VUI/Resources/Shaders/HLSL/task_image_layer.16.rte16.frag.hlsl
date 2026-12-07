//
//  File: task_image_layer.16.rte16.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define COLOR_OUTPUT SV_Target2
#define IMAGE_OUTPUT_TYPE half4
#define task_image task_image_layer
#define RASTER_IMAGE_COORDINATES
#define AFFINE_IMAGE_COORDINATES
#include "task_image.hlsli"
