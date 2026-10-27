// Sample original image pixel centers through the public image descriptor pair.
[[vk::binding(0, 0)]] Texture2D<float4> sourceImage;
[[vk::binding(16, 0)]] SamplerState sourceSampler;

float4 bitmap_source(float4 position : SV_Position) : SV_Target0
{
    uint width;
    uint height;
    sourceImage.GetDimensions(width, height);
    return sourceImage.SampleLevel(sourceSampler, position.xy / float2(width, height), 0);
}
