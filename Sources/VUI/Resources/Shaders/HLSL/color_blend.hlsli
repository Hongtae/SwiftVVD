//
//  File: color_blend.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include "blend_functions.hlsli"

// Source and target are associated colors. Coverage is applied by the caller
// after composition, so it must not be folded into these operands.
BLEND_VALUE4 compose_color(uint function, BLEND_VALUE4 src, BLEND_VALUE4 dst)
{
    switch (function)
    {
    case 0: return src;
    case 1: return BLEND_VALUE4(0.0, 0.0, 0.0, 0.0);
    case 3: return BLEND_ROUND(src * dst.a);
    case 4: return BLEND_ROUND(src * BLEND_ROUND(BLEND_VALUE(1.0) - dst.a));
    case 7: return BLEND_ROUND(dst * src.a);
    case 9: return BLEND_ROUND(mad(dst, src.a,
        BLEND_ROUND(src * BLEND_ROUND(BLEND_VALUE(1.0) - dst.a))));
    case 14:
    {
        BLEND_VALUE3 rgb = BLEND_ROUND(mad(BLEND_ROUND(src.rgb * BLEND_VALUE(-2.0)),
            dst.rgb, BLEND_ROUND(src.rgb + dst.rgb)));
        return BLEND_VALUE4(rgb, BLEND_ROUND(mad(dst.a,
            BLEND_ROUND(BLEND_VALUE(1.0) - src.a), src.a)));
    }
    case 25:
    {
        BLEND_VALUE4 outside = BLEND_ROUND(mad(dst, BLEND_ROUND(BLEND_VALUE(1.0) - src.a),
            BLEND_ROUND(src * BLEND_ROUND(BLEND_VALUE(1.0) - dst.a))));
        return BLEND_ROUND(mad(dst, src, outside));
    }
    case 26:
    {
        BLEND_VALUE3 low = BLEND_ROUND(src.rgb * BLEND_ROUND(dst.rgb * BLEND_VALUE(2.0)));
        BLEND_VALUE3 sum = BLEND_ROUND(mad(src.rgb, dst.a,
            BLEND_ROUND(dst.rgb * BLEND_ROUND(src.a - src.rgb))));
        BLEND_VALUE3 high = BLEND_ROUND(mad(sum, BLEND_VALUE(2.0), -BLEND_ROUND(src.a * dst.a)));
        return compose_pdf(src, dst, select(dst.rgb > BLEND_ROUND(dst.a * BLEND_VALUE(0.5)), high, low));
    }
    case 27:
        return compose_pdf(src, dst, min(BLEND_ROUND(src.a * dst.rgb), BLEND_ROUND(src.rgb * dst.a)));
    case 28:
        return compose_pdf(src, dst, max(BLEND_ROUND(src.a * dst.rgb), BLEND_ROUND(src.rgb * dst.a)));
    case 29: return compose_color_dodge(src, dst);
    case 30: return compose_color_burn(src, dst);
    case 31: return compose_soft_light(src, dst);
    case 32:
    {
        BLEND_VALUE3 low = BLEND_ROUND(src.rgb * BLEND_ROUND(dst.rgb * BLEND_VALUE(2.0)));
        BLEND_VALUE3 high = BLEND_ROUND(mad(
            BLEND_ROUND(BLEND_ROUND(dst.a - dst.rgb) * BLEND_VALUE(-2.0)),
            BLEND_ROUND(src.a - src.rgb), BLEND_ROUND(src.a * dst.a)));
        return compose_pdf(src, dst, select(src.rgb > BLEND_ROUND(src.a * BLEND_VALUE(0.5)), high, low));
    }
    case 33:
        return compose_pdf(src, dst, abs(BLEND_ROUND(mad(dst.rgb, src.a, BLEND_ROUND(-src.rgb * dst.a)))));
    case 36: return compose_hue(src, dst);
    case 37: return compose_saturation(src, dst);
    case 38:
    case 39:
    {
        BLEND_VALUE4 outside = BLEND_ROUND(mad(src, BLEND_ROUND(BLEND_VALUE(1.0) - dst.a),
            BLEND_ROUND(dst * BLEND_ROUND(BLEND_VALUE(1.0) - src.a))));
        BLEND_VALUE product = BLEND_ROUND(src.a * dst.a);
        BLEND_VALUE3 sourceColor = BLEND_ROUND(src.rgb / max(src.a, BLEND_VALUE(0.005001068115234375)));
        BLEND_VALUE3 targetColor = BLEND_ROUND(dst.rgb / max(dst.a, BLEND_VALUE(0.005001068115234375)));
        BLEND_VALUE3 color = function == 38 ? setLuminance(sourceColor, luminance(targetColor))
            : setLuminance(targetColor, luminance(sourceColor));
        return BLEND_VALUE4(BLEND_ROUND(mad(color, product, outside.rgb)), BLEND_ROUND(product + outside.a));
    }
    case 44: return compose_plus_darker(src, dst);
    }
    return src;
}
