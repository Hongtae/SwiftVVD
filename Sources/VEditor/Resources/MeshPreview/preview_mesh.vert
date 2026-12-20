#version 450

layout (location = 0) in vec3 inPos;
layout (location = 1) in vec3 inNormal;
layout (location = 2) in vec2 inTexCoord;

layout (push_constant) uniform Constants
{
    mat4 transform;
    mat3 normalTransform;
    vec4 light;
} pc;

layout (location = 0) out vec3 outNormal;
layout (location = 1) flat out vec4 outLight;
layout (location = 2) out vec2 outTexCoord;

out gl_PerVertex
{
    vec4 gl_Position;
};

void main()
{
    gl_Position = pc.transform * vec4(inPos, 1.0);
    outNormal = pc.normalTransform * inNormal;
    outLight = pc.light;
    outTexCoord = inTexCoord;
}
