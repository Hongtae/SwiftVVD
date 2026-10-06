//
//  File: layer_spill_masked_half.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#define SPILL_MASKED
#define SPILL_OUTPUT_TYPE half4
#define layer_spill layer_spill_masked_half
#include "layer_spill.frag.hlsl"
