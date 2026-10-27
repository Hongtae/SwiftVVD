#include "../../../../Sources/VUI/Resources/Shaders/HLSL/float32_fma.hlsli"

[[vk::binding(0, 0)]] StructuredBuffer<uint4> inputs;
[[vk::binding(1, 0)]] RWStructuredBuffer<uint2> outputs;

[numthreads(64, 1, 1)]
void float32_fma(uint3 id : SV_DispatchThreadID) {
    if (id.x >= inputs[0].w) return;
    uint4 bits = inputs[id.x];
    float a = asfloat(bits.x), b = asfloat(bits.y), c = asfloat(bits.z);
    outputs[id.x] = uint2(asuint(fused_multiply_add(a, b, c)), asuint(a / b));
}
