//
//  File: task_threshold_neighbors.p16c.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define COLOR_OUTPUT SV_Target0
#define COLOR_ATTACHMENT 0
#define inline_threshold task_threshold_neighbors
#include "inline_threshold.p16c.frag.hlsl"
