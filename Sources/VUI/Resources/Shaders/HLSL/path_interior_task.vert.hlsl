//
//  File: path_interior_task.vert.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "path_curve.hlsli"

float4 path_interior_task(uint vertex_id : SV_VertexID, uint instance_id : SV_InstanceID) : SV_Position {
    uint corner = vertex_id & 3;
    return path_curve_position(instance_id * 21 + (vertex_id >> 2), corner == 0 ? 2 : corner - 1);
}
