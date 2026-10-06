// Mixed scalar and variable arguments use separate portable binding layouts.
struct Arguments {
    float2 lead;
    float3 triple;
    float4 _color_tint;
    float4 rect;
    uint _argument4Count;
    uint _argument5Count;
    uint _argument6Count;
};
[[vk::push_constant]] ConstantBuffer<Arguments> arguments;
[[vk::binding(4, 2)]] StructuredBuffer<float> values;
[[vk::binding(5, 2)]] StructuredBuffer<uint> raw;
[[vk::binding(6, 2)]] StructuredBuffer<float4> _color_colors;
[[vk::binding(0, 0)]] Texture2D<float4> imageTexture;
[[vk::binding(16, 0)]] SamplerState imageSampler;
float narrow(float value) { return f16tof32(f32tof16(value)); }
float4 argument_storage() : SV_Target0 {
    uint n = arguments._argument5Count;
    float byteValue = n ? float((raw[(n - 1) / 4] >> (8 * ((n - 1) % 4))) & 255) : 0;
    float red = narrow(arguments.lead.x + (arguments._argument4Count ? values[arguments._argument4Count - 1] * 0.25 : 0));
    float green = narrow(arguments.triple.y * 0.5 + byteValue / 1024.0);
    float blue = narrow(narrow(arguments._color_tint.b * 0.25) +
        (arguments._argument6Count ? narrow(_color_colors[arguments._argument6Count - 1].x * 0.25) : 0));
    blue = narrow(blue + narrow(arguments.rect.z / 128.0));
    blue = narrow(blue + narrow(narrow(imageTexture.SampleLevel(imageSampler, float2(0.5, 0.5), 0).b) * 0.25));
    return float4(red, green, blue, 1);
}
