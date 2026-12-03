//
//  File: path_edges_task.frag.hlsl
//  Author: Hongtae Kim (tiff2766@gmail.com)
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

struct Product {
    uint low;
    uint high;
};

// OpUMulExtended compares exact cross products without shaderInt64.
[[vk::ext_instruction(151)]]
Product wide_product(uint a, uint b);

bool product_less(uint a, uint b, uint c, uint d) {
    Product left = wide_product(a, b);
    Product right = wide_product(c, d);
    return left.high < right.high || (left.high == right.high && left.low < right.low);
}

struct DiamondInterval {
    uint first;
    uint last;
    uint length;
    bool exits;
};

bool diamond_interval(int start, int end, out DiamondInterval interval) {
    if (start == end) {
        interval.first = 0;
        interval.last = 1;
        interval.length = 1;
        interval.exits = false;
        return -128 < start && start < 128;
    }
    int length = abs(end - start);
    int near_edge = end > start ? -128 - start : start - 128;
    int far_edge = end > start ? 128 - start : start + 128;
    interval.first = uint(max(0, near_edge));
    interval.last = uint(max(0, min(length, far_edge)));
    interval.length = uint(length);
    interval.exits = far_edge <= length;
    return near_edge < length && far_edge > 0;
}

bool exits_right_corner(int2 start, int2 end) {
    int2 delta = end - start;
    if (abs(delta.y) <= abs(delta.x)) return false;

    // A y-major edge can leave the right corner without entering the
    // diamond's interior. A terminal contact does not exit.
    int direction = delta.y > 0 ? 1 : -1;
    if (start.y * direction > 0 || end.y * direction <= 0) return false;
    int distance_x = 128 - start.x;
    if (start.y == 0) return distance_x == 0;
    if (sign(distance_x) != sign(delta.x)) return false;
    Product to_corner = wide_product(uint(abs(distance_x)), uint(abs(delta.y)));
    Product along_edge = wide_product(uint(abs(start.y)), uint(abs(delta.x)));
    return to_corner.high == along_edge.high && to_corner.low == along_edge.low;
}

void path_edges_task(float4 position : SV_Position,
                     nointerpolation int4 endpoints : TEXCOORD0) {
    int2 center = int2(position.xy) * 256 + 128;
    int2 a = endpoints.xy - center;
    int2 b = endpoints.zw - center;
    if (exits_right_corner(a, b)) return;
    // Rotate the diamond into two slabs. Count a nonempty traversal that
    // reaches the exit, including an exit at the terminal endpoint.
    DiamondInterval u, v;
    if (!diamond_interval(a.x + a.y, b.x + b.y, u) ||
        !diamond_interval(a.x - a.y, b.x - b.y, v) ||
        !(u.exits || v.exits) ||
        !product_less(u.first, v.length, v.last, u.length) ||
        !product_less(v.first, u.length, u.last, v.length)) discard;
}
