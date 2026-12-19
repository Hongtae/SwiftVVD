//
//  File: viewport_grid.vert
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#version 450

layout(push_constant) uniform Camera {
    mat4 viewProjection;
    float pixelsPerPoint;
} camera;

layout(location = 0) out vec2 worldXZ;
layout(location = 1) flat out float scale;

void main() {
    // Leave room for antialiasing on the four outer edges.
    const vec2 corners[4] = vec2[4](
        vec2(-5.5, -5.5), vec2(5.5, -5.5),
        vec2(-5.5,  5.5), vec2(5.5,  5.5)
    );
    worldXZ = corners[gl_VertexIndex];
    scale = camera.pixelsPerPoint;
    gl_Position = camera.viewProjection * vec4(worldXZ.x, 0.0, worldXZ.y, 1.0);
}
