//
//  File: blend_functions.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef BLEND_VALUE
#define BLEND_VALUE float
#define BLEND_VALUE3 float3
#define BLEND_VALUE4 float4
#endif

BLEND_VALUE4 compose_pdf(BLEND_VALUE4 src, BLEND_VALUE4 dst, BLEND_VALUE3 term)
{
    BLEND_VALUE4 outside = mad(src, BLEND_VALUE(1.0) - dst.a,
        dst * (BLEND_VALUE(1.0) - src.a));
    return BLEND_VALUE4(outside.rgb + term, mad(src.a, dst.a, outside.a));
}

BLEND_VALUE4 compose_color_dodge(BLEND_VALUE4 src, BLEND_VALUE4 dst)
{
    const BLEND_VALUE epsilon = 0.005001068115234375;
    BLEND_VALUE3 delta = src.a - src.rgb;
    BLEND_VALUE3 numerator = src.a * (src.a * dst.rgb);
    BLEND_VALUE3 term = select(delta > epsilon, numerator / max(delta, epsilon), src.aaa);
    return compose_pdf(src, dst, term);
}

BLEND_VALUE4 compose_color_burn(BLEND_VALUE4 src, BLEND_VALUE4 dst)
{
    const BLEND_VALUE epsilon = 0.005001068115234375;
    BLEND_VALUE alphaProduct = src.a * dst.a;
    BLEND_VALUE3 numerator = (dst.a - dst.rgb) * (src.a * src.a);
    BLEND_VALUE3 term = select(src.rgb > epsilon,
        alphaProduct - numerator / max(src.rgb, epsilon), BLEND_VALUE3(0.0, 0.0, 0.0));
    return compose_pdf(src, dst, term);
}

BLEND_VALUE4 compose_soft_light(BLEND_VALUE4 src, BLEND_VALUE4 dst)
{
    const BLEND_VALUE epsilon = 0.005001068115234375;
    BLEND_VALUE3 doubledDestination = dst.rgb * BLEND_VALUE(2.0);
    BLEND_VALUE3 sourceFactor = mad(src.rgb, BLEND_VALUE(2.0), -src.a);
    BLEND_VALUE3 destinationFactor = dst.rgb * (-dst.rgb / max(dst.a, epsilon));
    BLEND_VALUE3 term = mad(doubledDestination, src.rgb, sourceFactor * destinationFactor);
    return compose_pdf(src, dst, term);
}

BLEND_VALUE4 compose_source_atop(BLEND_VALUE4 src, BLEND_VALUE4 dst)
{
    return mad(src, dst.a, dst * (BLEND_VALUE(1.0) - src.a));
}

BLEND_VALUE4 compose_destination_over(BLEND_VALUE4 src, BLEND_VALUE4 dst)
{
    return mad(src, BLEND_VALUE(1.0) - dst.a, dst);
}

BLEND_VALUE4 compose_plus_darker(BLEND_VALUE4 src, BLEND_VALUE4 dst)
{
    BLEND_VALUE combinedAlpha = src.a + dst.a;
    BLEND_VALUE alpha = saturate(combinedAlpha);
    return BLEND_VALUE4(src.rgb + dst.rgb + (alpha - combinedAlpha), alpha);
}

BLEND_VALUE4 compose_plus_lighter(BLEND_VALUE4 src, BLEND_VALUE4 dst)
{
    return BLEND_VALUE4(src.rgb + dst.rgb, saturate(src.a + dst.a));
}

BLEND_VALUE luminance(BLEND_VALUE3 color)
{
    return saturate(dot(color, BLEND_VALUE3(0.3, 0.59, 0.11)));
}

BLEND_VALUE saturation(BLEND_VALUE3 color)
{
    return max(color.r, max(color.g, color.b)) - min(color.r, min(color.g, color.b));
}

BLEND_VALUE3 setSaturation(BLEND_VALUE3 color, BLEND_VALUE value)
{
    BLEND_VALUE3 sorted = color.r > color.g ? color : color.grb;
    sorted = sorted.g > sorted.b ? sorted : sorted.rbg;
    sorted = sorted.r > sorted.g ? sorted : sorted.grb;
    if (sorted.r <= sorted.b)
        return BLEND_VALUE3(0.0, 0.0, 0.0);

    BLEND_VALUE3 maximumAxis = sorted.r == color.r ? BLEND_VALUE3(1.0, 0.0, 0.0)
        : sorted.r == color.g ? BLEND_VALUE3(0.0, 1.0, 0.0) : BLEND_VALUE3(0.0, 0.0, 1.0);
    BLEND_VALUE3 remainder = mad(-maximumAxis, color, color);
    BLEND_VALUE3 middleAxis = sorted.g == remainder.r ? BLEND_VALUE3(1.0, 0.0, 0.0)
        : sorted.g == remainder.g ? BLEND_VALUE3(0.0, 1.0, 0.0) : BLEND_VALUE3(0.0, 0.0, 1.0);
    BLEND_VALUE middle = ((sorted.g - sorted.b) * value) / (sorted.r - sorted.b);
    return mad(maximumAxis, value, middleAxis * middle);
}

BLEND_VALUE3 setLuminance(BLEND_VALUE3 color, BLEND_VALUE value)
{
    color += value - luminance(color);
    BLEND_VALUE l = luminance(color);
    BLEND_VALUE minimum = min(color.r, min(color.g, color.b));
    BLEND_VALUE maximum = max(color.r, max(color.g, color.b));
    if (minimum < BLEND_VALUE(0.0))
        color = mad(color - l, l / (l - minimum), l);
    if (maximum > BLEND_VALUE(1.0))
        color = mad(color - l, (BLEND_VALUE(1.0) - l) / (maximum - l), l);
    return color;
}

BLEND_VALUE4 compose_saturation(BLEND_VALUE4 src, BLEND_VALUE4 dst)
{
    BLEND_VALUE4 outside = mad(src, BLEND_VALUE(1.0) - dst.a,
        dst * (BLEND_VALUE(1.0) - src.a));
    BLEND_VALUE alphaProduct = src.a * dst.a;
    BLEND_VALUE3 sourceColor = src.rgb / max(src.a, BLEND_VALUE(0.005001068115234375));
    BLEND_VALUE3 destinationColor = dst.rgb / max(dst.a, BLEND_VALUE(0.005001068115234375));
    BLEND_VALUE3 color = setLuminance(setSaturation(destinationColor, saturation(sourceColor)),
        luminance(destinationColor));
    return BLEND_VALUE4(mad(color, alphaProduct, outside.rgb), outside.a + alphaProduct);
}

BLEND_VALUE4 compose_hue(BLEND_VALUE4 src, BLEND_VALUE4 dst)
{
    BLEND_VALUE4 outside = mad(src, BLEND_VALUE(1.0) - dst.a,
        dst * (BLEND_VALUE(1.0) - src.a));
    BLEND_VALUE alphaProduct = src.a * dst.a;
    BLEND_VALUE3 sourceColor = src.rgb / max(src.a, BLEND_VALUE(0.005001068115234375));
    BLEND_VALUE3 destinationColor = dst.rgb / max(dst.a, BLEND_VALUE(0.005001068115234375));
    BLEND_VALUE3 color = setLuminance(setSaturation(sourceColor, saturation(destinationColor)),
        luminance(destinationColor));
    return BLEND_VALUE4(mad(color, alphaProduct, outside.rgb), outside.a + alphaProduct);
}
