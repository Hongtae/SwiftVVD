//
//  File: primitive_tile_center.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

// Convert an exact signed tile center to binary32 toward zero. A direct
// integer-to-float conversion can move a boundary by one unit in the last place.
float tileCenter(int value, int exponent)
{
    if (value == 0) return 0.0;
    uint magnitude = uint(abs(value));
    int leading = firstbithigh(magnitude);
    uint mantissa = leading >= 23 ? magnitude >> (leading - 23) : magnitude << (23 - leading);
    uint sign = value < 0 ? 0x80000000u : 0u;
    return asfloat(sign | (uint(leading + exponent + 127) << 23) | (mantissa & 0x7fffffu));
}
