#version 450

layout (binding = 1) uniform sampler2D tex;

layout (location = 0) in vec3 normal;
layout (location = 1) flat in vec4 light;
layout (location = 2) in vec2 texCoord;

layout (location = 0) out vec4 outFragColor;

void main()
{
    vec4 base = texture(tex, texCoord);
    if (light.w > 0.0 && dot(normal, normal) > 0.0) {
        float diffuse = max(dot(normalize(normal), light.xyz), 0.0);
        base.rgb *= mix(1.0, diffuse, light.w);
    }
    outFragColor = base;
}
