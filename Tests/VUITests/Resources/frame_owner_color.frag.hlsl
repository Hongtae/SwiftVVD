#include "custom_shader.hlsli"

struct Arguments
{
    float value;
    DrawingContext _drawingContext;
};

[[vk::push_constant]] ConstantBuffer<Arguments> arguments;

float4 frame_owner_color() : SV_Target0
{
    return shaderHalf(float4(arguments.value, 0.25, 0.5, 1));
}
