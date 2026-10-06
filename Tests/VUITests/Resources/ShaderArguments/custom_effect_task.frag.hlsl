#include "custom_shader.hlsli"
struct Arguments {
    float2 offset;
    float gain;
    DrawingContext _drawingContext;
};
[[vk::push_constant]] ConstantBuffer<Arguments> arguments;
[[vk::binding(0, 0)]] Texture2D<float4> sourceTexture;
[[vk::binding(1, 0)]] SamplerState sourceSampler;
struct FragmentInput {
    [[vk::location(2)]] noperspective float2 position : TEXCOORD1;
};
float4 custom_effect_task(FragmentInput input) : SV_Target0 {
    float4 color = sampleLayer(arguments._drawingContext, sourceTexture,
                               sourceSampler, input.position + arguments.offset);
#if DISTORTION
    return color;
#else
    return shaderHalf(color * shaderHalf(arguments.gain));
#endif
}
