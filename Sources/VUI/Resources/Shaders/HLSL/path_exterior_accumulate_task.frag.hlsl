//
//  File: path_exterior_accumulate_task.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define PATH_ACCUMULATOR_ATTACHMENT 1
#define path_exterior_accumulate path_exterior_accumulate_task
#define SV_Target0 SV_Target1
#include "path_exterior_accumulate.frag.hlsl"
