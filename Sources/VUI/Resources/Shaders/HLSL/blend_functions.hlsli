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

#ifndef BLEND_ROUND
#define BLEND_ROUND(value) (value)
#endif

BLEND_VALUE4 compose_pdf(BLEND_VALUE4 src, BLEND_VALUE4 dst, BLEND_VALUE3 term)
{
    BLEND_VALUE4 outside = BLEND_ROUND(mad(src, BLEND_ROUND(BLEND_VALUE(1.0) - dst.a),
        BLEND_ROUND(dst * BLEND_ROUND(BLEND_VALUE(1.0) - src.a))));
    return BLEND_VALUE4(BLEND_ROUND(outside.rgb + term), BLEND_ROUND(mad(src.a, dst.a, outside.a)));
}

BLEND_VALUE4 compose_color_dodge(BLEND_VALUE4 src, BLEND_VALUE4 dst)
{
    const BLEND_VALUE epsilon = 0.005001068115234375;
    BLEND_VALUE3 delta = BLEND_ROUND(src.a - src.rgb);
    BLEND_VALUE3 numerator = BLEND_ROUND(src.a * BLEND_ROUND(src.a * dst.rgb));
    BLEND_VALUE3 term = select(delta > epsilon, BLEND_ROUND(numerator / max(delta, epsilon)), src.aaa);
    return compose_pdf(src, dst, term);
}

BLEND_VALUE4 compose_color_burn(BLEND_VALUE4 src, BLEND_VALUE4 dst)
{
    const BLEND_VALUE epsilon = 0.005001068115234375;
    BLEND_VALUE alphaProduct = BLEND_ROUND(src.a * dst.a);
    BLEND_VALUE3 numerator = BLEND_ROUND(BLEND_ROUND(dst.a - dst.rgb) * BLEND_ROUND(src.a * src.a));
    BLEND_VALUE3 term = select(src.rgb > epsilon,
        BLEND_ROUND(alphaProduct - BLEND_ROUND(numerator / max(src.rgb, epsilon))), BLEND_VALUE3(0.0, 0.0, 0.0));
    return compose_pdf(src, dst, term);
}

BLEND_VALUE4 compose_soft_light(BLEND_VALUE4 src, BLEND_VALUE4 dst)
{
    const BLEND_VALUE epsilon = 0.005001068115234375;
    BLEND_VALUE3 doubledDestination = BLEND_ROUND(dst.rgb * BLEND_VALUE(2.0));
    BLEND_VALUE3 sourceFactor = BLEND_ROUND(mad(src.rgb, BLEND_VALUE(2.0), -src.a));
    BLEND_VALUE3 destinationFactor = BLEND_ROUND(dst.rgb * BLEND_ROUND(-dst.rgb / max(dst.a, epsilon)));
    BLEND_VALUE3 term = BLEND_ROUND(mad(doubledDestination, src.rgb, BLEND_ROUND(sourceFactor * destinationFactor)));
    return compose_pdf(src, dst, term);
}

BLEND_VALUE4 compose_source_atop(BLEND_VALUE4 src, BLEND_VALUE4 dst)
{
    return BLEND_ROUND(mad(src, dst.a, BLEND_ROUND(dst * BLEND_ROUND(BLEND_VALUE(1.0) - src.a))));
}

BLEND_VALUE4 compose_destination_over(BLEND_VALUE4 src, BLEND_VALUE4 dst)
{
    return BLEND_ROUND(mad(src, BLEND_ROUND(BLEND_VALUE(1.0) - dst.a), dst));
}

BLEND_VALUE4 compose_plus_darker(BLEND_VALUE4 src, BLEND_VALUE4 dst)
{
    BLEND_VALUE combinedAlpha = BLEND_ROUND(src.a + dst.a);
    BLEND_VALUE alpha = saturate(combinedAlpha);
    return BLEND_VALUE4(BLEND_ROUND(BLEND_ROUND(src.rgb + dst.rgb) + BLEND_ROUND(alpha - combinedAlpha)), alpha);
}

BLEND_VALUE4 compose_plus_lighter(BLEND_VALUE4 src, BLEND_VALUE4 dst)
{
    return BLEND_VALUE4(BLEND_ROUND(src.rgb + dst.rgb), saturate(BLEND_ROUND(src.a + dst.a)));
}

BLEND_VALUE luminance(BLEND_VALUE3 color)
{
    return saturate(BLEND_ROUND(dot(color, BLEND_ROUND(BLEND_VALUE3(0.3, 0.59, 0.11)))));
}

BLEND_VALUE saturation(BLEND_VALUE3 color)
{
    return BLEND_ROUND(max(color.r, max(color.g, color.b)) - min(color.r, min(color.g, color.b)));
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
    BLEND_VALUE3 remainder = BLEND_ROUND(mad(-maximumAxis, color, color));
    BLEND_VALUE3 middleAxis = sorted.g == remainder.r ? BLEND_VALUE3(1.0, 0.0, 0.0)
        : sorted.g == remainder.g ? BLEND_VALUE3(0.0, 1.0, 0.0) : BLEND_VALUE3(0.0, 0.0, 1.0);
    BLEND_VALUE middle = BLEND_ROUND(BLEND_ROUND(BLEND_ROUND(sorted.g - sorted.b) * value) / BLEND_ROUND(sorted.r - sorted.b));
    return BLEND_ROUND(mad(maximumAxis, value, BLEND_ROUND(middleAxis * middle)));
}

BLEND_VALUE3 setLuminance(BLEND_VALUE3 color, BLEND_VALUE value)
{
    color = BLEND_ROUND(color + BLEND_ROUND(value - luminance(color)));
    BLEND_VALUE l = luminance(color);
    BLEND_VALUE minimum = min(color.r, min(color.g, color.b));
    BLEND_VALUE maximum = max(color.r, max(color.g, color.b));
    if (minimum < BLEND_VALUE(0.0))
        color = BLEND_ROUND(mad(BLEND_ROUND(color - l), BLEND_ROUND(l / BLEND_ROUND(l - minimum)), l));
    if (maximum > BLEND_VALUE(1.0))
        color = BLEND_ROUND(mad(BLEND_ROUND(color - l),
            BLEND_ROUND(BLEND_ROUND(BLEND_VALUE(1.0) - l) / BLEND_ROUND(maximum - l)), l));
    return color;
}

BLEND_VALUE4 compose_saturation(BLEND_VALUE4 src, BLEND_VALUE4 dst)
{
    BLEND_VALUE4 outside = BLEND_ROUND(mad(src, BLEND_ROUND(BLEND_VALUE(1.0) - dst.a),
        BLEND_ROUND(dst * BLEND_ROUND(BLEND_VALUE(1.0) - src.a))));
    BLEND_VALUE alphaProduct = BLEND_ROUND(src.a * dst.a);
    BLEND_VALUE3 sourceColor = BLEND_ROUND(src.rgb / max(src.a, BLEND_VALUE(0.005001068115234375)));
    BLEND_VALUE3 destinationColor = BLEND_ROUND(dst.rgb / max(dst.a, BLEND_VALUE(0.005001068115234375)));
    BLEND_VALUE3 color = setLuminance(setSaturation(destinationColor, saturation(sourceColor)),
        luminance(destinationColor));
    return BLEND_VALUE4(BLEND_ROUND(mad(color, alphaProduct, outside.rgb)), BLEND_ROUND(outside.a + alphaProduct));
}

BLEND_VALUE4 compose_hue(BLEND_VALUE4 src, BLEND_VALUE4 dst)
{
    BLEND_VALUE4 outside = BLEND_ROUND(mad(src, BLEND_ROUND(BLEND_VALUE(1.0) - dst.a),
        BLEND_ROUND(dst * BLEND_ROUND(BLEND_VALUE(1.0) - src.a))));
    BLEND_VALUE alphaProduct = BLEND_ROUND(src.a * dst.a);
    // Narrow the quotients, not the reciprocal. An intermediate Half
    // reciprocal can merge adjacent channels before saturation is set.
    BLEND_VALUE3 sourceColor = BLEND_ROUND(BLEND_VALUE3(float3(src.rgb) / max(float(src.a), 0.005001068115234375)));
    BLEND_VALUE3 destinationColor = BLEND_ROUND(BLEND_VALUE3(float3(dst.rgb) / max(float(dst.a), 0.005001068115234375)));
    BLEND_VALUE3 color = setLuminance(setSaturation(sourceColor, saturation(destinationColor)),
        luminance(destinationColor));
    return BLEND_VALUE4(BLEND_ROUND(mad(color, alphaProduct, outside.rgb)), BLEND_ROUND(outside.a + alphaProduct));
}
