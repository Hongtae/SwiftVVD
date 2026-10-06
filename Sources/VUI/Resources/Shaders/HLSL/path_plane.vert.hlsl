//
//  File: path_plane.vert.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

float4 path_plane(uint id : SV_VertexID) : SV_Position {
    const float2 points[3] = { float2(-1, -1), float2(3, -1), float2(-1, 3) };
    return float4(points[id], 0, 1);
}
