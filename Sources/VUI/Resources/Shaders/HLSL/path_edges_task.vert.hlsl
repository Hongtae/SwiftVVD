//
//  File: path_edges_task.vert.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "path_curve.hlsli"

float4 path_edges_task(uint vertex_id : SV_VertexID, uint instance_id : SV_InstanceID) : SV_Position {
    return path_curve_position(instance_id * 32 + (vertex_id >> 1), vertex_id & 1);
}
