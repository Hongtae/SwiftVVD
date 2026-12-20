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
    float halfWidth;
    float halfDepth;
} camera;

layout(location = 0) out vec2 worldXZ;
layout(location = 1) flat out vec3 grid;

void main() {
    // Leave room for antialiasing on the four outer edges.
    const vec2 corners[4] = vec2[4](
        vec2(-1.0, -1.0), vec2(1.0, -1.0),
        vec2(-1.0,  1.0), vec2(1.0,  1.0)
    );
    grid = vec3(camera.halfWidth, camera.halfDepth, camera.pixelsPerPoint);
    // Keep the local corner calculation separate from the projection.
    precise vec2 pos = corners[gl_VertexIndex] * (grid.xy + 0.5);
    worldXZ = pos;
    gl_Position = camera.viewProjection * vec4(worldXZ.x, 0.0, worldXZ.y, 1.0);
}
