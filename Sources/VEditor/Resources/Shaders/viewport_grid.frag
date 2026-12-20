//
//  File: viewport_grid.frag
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#version 450

layout(location = 0) in vec2 worldXZ;
layout(location = 1) flat in vec3 grid;
layout(location = 0) out vec4 color;

void main() {
    // Derivatives convert world distances to perpendicular pixel distances
    // so both axes stay legible at glancing angles.
    vec2 dx = dFdx(worldXZ);
    vec2 dy = dFdy(worldXZ);
    vec2 density = 1.0 / max(sqrt(dx * dx + dy * dy), vec2(1e-6));
    vec2 edge = (abs(worldXZ) - grid.xy) * density;
    float border = max(edge.x, edge.y);
    float scale = grid.z;
    float halfWidth = max(0.5, 0.38 * scale);
    // The margin is only for filtering. It must not occlude other draws.
    if (border >= halfWidth + 0.5) discard;
    vec2 cell = worldXZ + fract(grid.xy);
    vec2 d = abs(cell - round(cell)) * density;
    vec2 lines = clamp(halfWidth + 0.5 - d, 0.0, 1.0)
               * smoothstep(vec2(1.0), vec2(4.0), density);
    vec2 axes = clamp(0.7 * scale + 0.5 - abs(worldXZ) * density, 0.0, 1.0);

    vec3 background = vec3(0.076, 0.096, 0.129);
    vec3 ground = vec3(0.116, 0.146, 0.194);
    vec3 surface = mix(ground, vec3(0.35, 0.41, 0.49), max(lines.x, lines.y));
    surface = mix(surface, vec3(0.27, 0.67, 0.94), axes.x);
    surface = mix(surface, vec3(0.95, 0.40, 0.35), axes.y);
    color = vec4(mix(background, surface, clamp(halfWidth + 0.5 - border, 0.0, 1.0)), 1.0);
}
