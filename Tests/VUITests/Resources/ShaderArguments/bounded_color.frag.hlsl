struct Arguments { float a; float b; };
[[vk::push_constant]] ConstantBuffer<Arguments> arguments;
float4 bounded_color() : SV_Target0 { return float4(arguments.a, arguments.b, 0.125, 0.5); }
