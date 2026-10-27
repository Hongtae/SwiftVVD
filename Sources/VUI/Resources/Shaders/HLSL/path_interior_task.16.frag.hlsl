//
//  File: path_interior_task.16.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

half2 path_interior_task(bool front : SV_IsFrontFace) : SV_Target1 {
    return half2(0, front ? half(1) : half(-1));
}
