// Pointer arguments and a sampled image remain independent task operands.
struct Arguments { uint _argument0Count; };
[[vk::push_constant]] ConstantBuffer<Arguments> arguments;
[[vk::binding(0, 2)]] StructuredBuffer<float> values;
[[vk::binding(0, 0)]] Texture2D<float4> imageTexture;
[[vk::binding(16, 0)]] SamplerState imageSampler;
float4 custom_task() : SV_Target0
{
    float4 value = float4(values[0], values[arguments._argument0Count - 1],
                         imageTexture.SampleLevel(imageSampler, float2(0.5, 0.5), 0).b, 1);
    return float4(f16tof32(f32tof16(value)));
}
