//
//  File: glyph_mask_task.vert.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

struct MaskGlobals {
    float4 axes;
    float2 origin;
    float depth;
};
[[vk::push_constant]] ConstantBuffer<MaskGlobals> globals;
[[vk::binding(0, 0)]] ByteAddressBuffer cells;

struct MaskVertex {
    float4 position : SV_Position;
    noperspective float offset : TEXCOORD0;
    noperspective float size : TEXCOORD1;
    noperspective float index : TEXCOORD2;
};

MaskVertex glyph_mask_task(uint vertex : SV_VertexID, uint instance : SV_InstanceID) {
    uint4 packed = cells.Load4((instance & 65535) * 16);
    float2 origin = float2(asint(packed.x << 16) >> 16, asint(packed.x) >> 16);
    float2 size = float2(asint(packed.y << 16) >> 16, asint(packed.y) >> 16);
    float2 corner = float2(vertex == 0 || vertex == 3 ? 0 : 1, vertex > 1 ? 1 : 0);
    float2 local = corner * size;
    float2 location = local + origin;
    MaskVertex result;
    result.position = float4(mad(location.x, globals.axes.xy,
        mad(location.y, globals.axes.zw, globals.origin)), globals.depth * 0x1p-32, 1);
    result.offset = float(asint(packed.z));
    result.size = float(asint(packed.w));
    result.index = (local.y - 0.5) * size.x + local.x;
    return result;
}
