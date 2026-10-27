[[vk::binding(0, 0)]] Texture2D<float4> sourceImage;
[[vk::binding(16, 0)]] SamplerState sourceSampler;
float4 metadata_image() : SV_Target0 {
    return sourceImage.SampleLevel(sourceSampler, float2(0.5, 0.5), 0);
}
