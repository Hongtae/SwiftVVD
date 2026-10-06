//
//  File: primitive_distance.hlsli
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

float primitiveContinuousLength(float2 value, float radius)
{
    float lengthValue = length(value);
    float a = min(abs(value.x), abs(value.y));
    float b = mad(max(radius - lengthValue, 0.0), 0.25, max(abs(value.x), abs(value.y)));
    float denominator = dot(float2(a, b), float2(0.361, 0.639));
    float t = denominator != 0.0 ? a / denominator : 0.0;
    float polynomial = t * t * t * mad(t, mad(t, -0.538410, 1.346025), -0.897350);
    return mad(polynomial, radius, lengthValue);
}

float primitiveCornerDistance(float2 cornerPosition, float radius, bool continuous)
{
    if (radius == 0.0) return max(-cornerPosition.x, -cornerPosition.y);
    float2 offset = cornerPosition - radius;
    if (offset.x < 0.0)
    {
        if (offset.y < 0.0)
            return (continuous ? primitiveContinuousLength(offset, radius) : length(offset)) - radius;
        return -cornerPosition.x;
    }
    if (offset.y < 0.0) return -cornerPosition.y;
    return -max(cornerPosition.x, cornerPosition.y);
}

float primitiveDistance(uint kind, float2 position, float2 edges, float4 cornerRadii)
{
    float2 q = abs(position) - edges;
    float d = max(q.x, q.y);
    if (kind == 3)
        d = length(max(q, 0.0)) + min(d, 0.0) - cornerRadii.x;
    else if (kind == 4)
        d = primitiveContinuousLength(max(q, 0.0), cornerRadii.x) + min(d, 0.0) - cornerRadii.x;
    else if (kind == 5)
        d = length(position) - cornerRadii.x;
    else if (kind == 6 || kind == 7)
    {
        uint corner = position.y < 0.0
            ? (position.x < 0.0 ? 0 : 1)
            : (position.x < 0.0 ? 3 : 2);
        float radius = cornerRadii[corner];
        q = abs(position) + radius - edges;
        d = max(q.x, q.y);
        if (kind == 6)
            d = length(max(q, 0.0)) + min(d, 0.0) - radius;
        else
            d = primitiveContinuousLength(max(q, 0.0), radius) + min(d, 0.0) - radius;
    }
    else if (kind == 8 || kind == 9)
    {
        bool continuous = kind == 9;
        float topLeft = primitiveCornerDistance(position + edges, cornerRadii.x, continuous);
        float topRight = primitiveCornerDistance(float2(-position.x, position.y) + edges,
                                                 cornerRadii.y, continuous);
        float bottomRight = primitiveCornerDistance(-position + edges, cornerRadii.z, continuous);
        float bottomLeft = primitiveCornerDistance(float2(position.x, -position.y) + edges,
                                                  cornerRadii.w, continuous);
        d = max(max(max(topLeft, topRight), bottomRight), bottomLeft);
    }
    else if (kind == 10)
    {
        float2 continuousVector = max(q + cornerRadii.x, 0.0);
        float continuous = primitiveContinuousLength(continuousVector, cornerRadii.x) - cornerRadii.x;
        float2 circularVector = q + cornerRadii.y;
        float circular = length(max(circularVector, 0.0)) - cornerRadii.y;
        float2 direction = circularVector * rsqrt(dot(circularVector, circularVector));
        float weight = saturate(dot(direction, float2(cornerRadii.z, cornerRadii.w)));
        d = lerp(continuous, circular, weight * weight);
    }

    return d;
}
