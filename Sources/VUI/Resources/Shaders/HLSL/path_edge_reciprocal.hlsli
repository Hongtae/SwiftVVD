//
//  File: path_edge_reciprocal.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#ifndef PATH_EDGE_RECIPROCAL_INCLUDED
#define PATH_EDGE_RECIPROCAL_INCLUDED

#include "float32_fma.hlsli"

struct ReciprocalCoefficients {
    uint2 stage_base;
    uint stage_rate;
    uint2 linear_rate;
    uint constant;
};

// Cubic reciprocal coefficients for 32 equal segments of the normalized
// denominator. In segment j, write the denominator as (a + x) / 64, with
// a = 65 + 2*j and -1 <= x < 1. The cubic is C*(a - x)*(a*a + x*x - 1),
// with C = 2^33 / (8*a^4 - 8*a*a + 1), in normalized output ULPs.
// The constant rounds up to an eighth of an ULP. The other coefficients are
// scaled to eighths with 40 fractional bits, with rates per mantissa step.
static const ReciprocalCoefficients reciprocal_coefficients[32] = {
    { uint2(4152139160u, 8009262u), 4037654291u, uint2(1577686664u, 496u), 132152839u },
    { uint2(237849456u, 7313111u), 3576657061u, uint2(754883785u, 467u), 128207979u },
    { uint2(2489087188u, 6695357u), 3179615611u, uint2(2085678367u, 440u), 124491805u },
    { uint2(2229735003u, 6145269u), 2836171713u, uint2(81783881u, 416u), 120984994u },
    { uint2(4188414512u, 5653829u), 2537872611u, uint2(2301011818u, 393u), 117670337u },
    { uint2(1629836798u, 5213426u), 2277780741u, uint2(3552027070u, 372u), 114532461u },
    { uint2(3440776552u, 4817601u), 2050171115u, uint2(3053340381u, 353u), 111557592u },
    { uint2(1461049357u, 4460855u), 1850295035u, uint2(121116060u, 336u), 108733349u },
    { uint2(4173766831u, 4138480u), 1674194376u, uint2(2744821173u, 319u), 106048575u },
    { uint2(3026177877u, 3846436u), 1518554674u, uint2(1805516267u, 304u), 103493188u },
    { uint2(3377033614u, 3581237u), 1380588233u, uint2(1130658301u, 290u), 101058054u },
    { uint2(412586930u, 3339869u), 1257940581u, uint2(305848556u, 277u), 98734881u },
    { uint2(4000851367u, 3119712u), 1148615206u, uint2(3257687864u, 264u), 96516119u },
    { uint2(911019441u, 2918489u), 1050912687u, uint2(1067904992u, 253u), 94394886u },
    { uint2(3213530137u, 2734205u), 963381225u, uint2(2033018968u, 242u), 92364888u },
    { uint2(3044557299u, 2565116u), 884776256u, uint2(1595204050u, 232u), 90420364u },
    { uint2(3429732803u, 2409687u), 814027317u, uint2(3813385490u, 222u), 88556027u },
    { uint2(4070480542u, 2266566u), 750210765u, uint2(4180153180u, 213u), 86767016u },
    { uint2(2380993701u, 2134559u), 692527203u, uint2(2503887824u, 205u), 85048858u },
    { uint2(2131876172u, 2012607u), 640282742u, uint2(2906358772u, 197u), 83397424u },
    { uint2(1207283751u, 1899771u), 592873384u, uint2(935737159u, 190u), 81808901u },
    { uint2(3496288800u, 1795214u), 549771954u, uint2(744650318u, 183u), 80279763u },
    { uint2(1555453099u, 1698192u), 510517131u, uint2(2203696041u, 176u), 78806740u },
    { uint2(1556219450u, 1608037u), 474704219u, uint2(900056663u, 170u), 77386799u },
    { uint2(3377838096u, 1524152u), 441977332u, uint2(1021185199u, 164u), 76017121u },
    { uint2(3537228653u, 1446002u), 412022787u, uint2(2468834400u, 158u), 74695084u },
    { uint2(2920544846u, 1373105u), 384563478u, uint2(858114511u, 153u), 73418245u },
    { uint2(1422533759u, 1305027u), 359354081u, uint2(401562819u, 148u), 72184325u },
    { uint2(370544911u, 1241376u), 336176955u, uint2(1023504927u, 143u), 70991195u },
    { uint2(3640913709u, 1181797u), 314838633u, uint2(2654368385u, 138u), 69836867u },
    { uint2(4159556033u, 1125971u), 295166796u, uint2(935134344u, 134u), 68719477u },
    { uint2(2673751216u, 1073607u), 277007674u, uint2(101721941u, 130u), 67637281u },
};

// Unsigned products and sums use low/high words to fit the shader's 32-bit
// integer capability requirement.
uint2 reciprocal_multiply(uint a, uint b) {
    uint low = (a & 0xffffu) * (b & 0xffffu);
    uint middle = (a >> 16) * (b & 0xffffu) + (low >> 16);
    uint cross = (a & 0xffffu) * (b >> 16) + (middle & 0xffffu);
    return uint2((cross << 16) | (low & 0xffffu),
                 (a >> 16) * (b >> 16) + (middle >> 16) + (cross >> 16));
}

uint2 reciprocal_multiply(uint2 a, uint b) {
    uint2 result = reciprocal_multiply(a.x, b);
    result.y += a.y * b;
    return result;
}

uint2 reciprocal_add(uint2 a, uint2 b) {
    uint low = a.x + b.x;
    return uint2(low, a.y + b.y + uint(low < a.x));
}

uint2 reciprocal_subtract(uint2 a, uint2 b) {
    return uint2(a.x - b.x, a.y - b.y - uint(a.x < b.x));
}

float divide_path_edge(float x, float y) {
    uint word = asuint(y);
    uint exponent = (word >> 23) & 255u;
    uint mantissa = word & 0x7fffffu;
    // Keep special operands, powers of two, and reciprocals near underflow
    // on the direct division path.
    if (exponent == 0 || exponent >= 253 || mantissa == 0) return x / y;

    ReciprocalCoefficients c = reciprocal_coefficients[mantissa >> 18];
    int t = int(mantissa & 0x3ffffu) - 131072;
    uint magnitude = uint(abs(t));
    uint2 stage_product = reciprocal_multiply(c.stage_rate, magnitude);
    uint2 stage = t < 0 ? reciprocal_add(c.stage_base, stage_product) :
                          reciprocal_subtract(c.stage_base, stage_product);
    // Round the coefficient of x*x upward before evaluating that term.
    uint rounded_stage = (stage.y >> 8) + uint(stage.x != 0 || (stage.y & 255u) != 0);

    uint2 quadratic = fma32_shift_left(
        reciprocal_multiply(reciprocal_multiply(magnitude, magnitude), rounded_stage), 3);
    uint2 value = reciprocal_add(uint2(0, c.constant << 5), quadratic);
    uint2 linear_product = reciprocal_multiply(c.linear_rate, magnitude);
    value = t < 0 ? reciprocal_add(value, linear_product) :
                    reciprocal_subtract(value, linear_product);

    // Round the resulting significand to nearest-even before restoring the
    // scale and sign. The multiply is rounded before the intercept's FMA.
    uint integer = value.y >> 8;
    uint residue = value.y & 255u;
    if (residue > 128u || (residue == 128u && (value.x != 0 || (integer & 1u) != 0))) {
        integer += 1;
    }
    uint normalized = 0x3e800000u + integer;
    uint restored = (normalized + (uint(127 - int(exponent)) << 23)) | (word & 0x80000000u);
    precise float slope = x * asfloat(restored);
    return slope;
}

#endif
