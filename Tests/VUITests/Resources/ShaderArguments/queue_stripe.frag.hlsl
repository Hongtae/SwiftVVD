struct Arguments { float red; float green; };
[[vk::push_constant]] ConstantBuffer<Arguments> arguments;

float4 queue_stripe() : SV_Target0 {
    return float4(arguments.red, arguments.green, 128.0 / 255.0, 1.0);
}
