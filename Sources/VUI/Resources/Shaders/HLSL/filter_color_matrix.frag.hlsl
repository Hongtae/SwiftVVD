//
//  File: filter_color_matrix.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "image.hlsli"
#ifdef LINEAR_COLOR
#include "color_transfer.hlsli"
#endif

struct Constants
{
    float colorMatrixR[5];
    float colorMatrixG[5];
    float colorMatrixB[5];
    float colorMatrixA[5];
    uint inputFlags;
};

[[vk::push_constant]] ConstantBuffer<Constants> constants;

#ifdef NORMALIZED_COLOR
struct ColorInfo { uint extendedRange; };
[[vk::binding(1, 0)]] ConstantBuffer<ColorInfo> frameColorInfo;
#endif

half4 filter_color_matrix(FragmentInput input) : SV_Target0
{
    float4 source = sampleImage(input.textureCoordinate) * input.color;
    if ((constants.inputFlags & 64) != 0)
    {
        if (constants.colorMatrixA[3] < 0.0)
        {
            // Fuse the inverse alpha transform before premultiplying the
            // replacement RGB, retaining Half operands and result.
            half alpha = mad(half(source.a), half(constants.colorMatrixA[3]),
                half(constants.colorMatrixA[4]));
            half3 color = half3(constants.colorMatrixR[4], constants.colorMatrixG[4],
                constants.colorMatrixB[4]);
            return half4(color * alpha, alpha);
        }
        float4 paint = float4(constants.colorMatrixR[4], constants.colorMatrixG[4],
            constants.colorMatrixB[4], constants.colorMatrixA[3]);
        paint = f16tof32(f32tof16(paint) & 0xffffu);
        paint.rgb = f16tof32(f32tof16(paint.rgb * paint.a) & 0xffffu);
        float alpha = f16tof32(f32tof16(source.a) & 0xffffu);
        return f16tof32(f32tof16(paint * alpha) & 0xffffu);
    }
    bool premultiplied = (constants.inputFlags & 4) != 0;
    bool preservesPremultipliedInput = (constants.inputFlags & 8) != 0;
    if ((constants.inputFlags & 1) != 0)
    {
#ifdef NORMALIZED_COLOR
        if (frameColorInfo.extendedRange == 0)
            source = round(saturate(source) * 255.0) / 255.0;
#endif
        source = f16tof32(f32tof16(source) & 0xffffu);
        // Straight-color recovery discards unstable low-alpha inputs before
        // applying the matrix. Direct color functions retain their input.
        if ((constants.inputFlags & 2) != 0 && !(source.a > f16tof32(0x1419)))
            source = 0.0;
    }
    if (source.a != 0.0 && !premultiplied && !preservesPremultipliedInput)
        source.rgb /= source.a;
#ifdef LINEAR_COLOR
    if (premultiplied && source.a != 0.0)
        source.rgb /= source.a;
    source.rgb = srgbToLinear(source.rgb);
    if (premultiplied)
        source.rgb *= source.a;
#endif

    float4 matrixR = float4(
        constants.colorMatrixR[0], constants.colorMatrixR[1],
        constants.colorMatrixR[2], constants.colorMatrixR[3]
    );
    float4 matrixG = float4(
        constants.colorMatrixG[0], constants.colorMatrixG[1],
        constants.colorMatrixG[2], constants.colorMatrixG[3]
    );
    float4 matrixB = float4(
        constants.colorMatrixB[0], constants.colorMatrixB[1],
        constants.colorMatrixB[2], constants.colorMatrixB[3]
    );
    float4 matrixA = float4(
        constants.colorMatrixA[0], constants.colorMatrixA[1],
        constants.colorMatrixA[2], constants.colorMatrixA[3]
    );
    float4 result = float4(
        dot(source, matrixR) + constants.colorMatrixR[4],
        dot(source, matrixG) + constants.colorMatrixG[4],
        dot(source, matrixB) + constants.colorMatrixB[4],
        dot(source, matrixA) + constants.colorMatrixA[4]
    );
    float3 offsets = float3(constants.colorMatrixR[4], constants.colorMatrixG[4], constants.colorMatrixB[4]);
    if (preservesPremultipliedInput)
        result.rgb = (result.rgb - offsets + offsets * source.a) * constants.colorMatrixA[3];
    if ((constants.inputFlags & 16) != 0)
        result.rgb *= source.a;
    if ((constants.inputFlags & 32) != 0)
        result.rgb += offsets * (source.a - 1.0);
#ifdef LINEAR_COLOR
    if (premultiplied)
        result = result.a > f16tof32(0x1419) ? float4(result.rgb / result.a, result.a) : 0.0;
    result.rgb = linearToSrgb(result.rgb);
    result.rgb *= result.a;
#else
    if (!premultiplied && !preservesPremultipliedInput)
        result.rgb *= result.a;
#endif
#ifdef NORMALIZED_COLOR
    if (frameColorInfo.extendedRange == 0)
        result = round(saturate(result) * 255.0) / 255.0;
#endif
    return result;
}
