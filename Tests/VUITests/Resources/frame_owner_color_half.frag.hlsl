#include "custom_shader.hlsli"

struct Arguments
{
    float value;
    DrawingContext _drawingContext;
};

[[vk::push_constant]] ConstantBuffer<Arguments> arguments;

float4 frame_owner_color() : SV_Target0
{
    half alpha = half(0.5);
    return float4(half4(half(arguments.value) * alpha, half(0.25) * alpha,
                        half(0.5) * alpha, alpha));
}
