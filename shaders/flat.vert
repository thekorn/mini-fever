#version 450

// xy in world units; z orders shapes, later shapes are closer.
layout(location = 0) in vec3 in_pos;
layout(location = 1) in vec4 in_color;

// World coordinates map to clip space as pos * scale + offset.
layout(push_constant) uniform Push {
    vec2 scale;
    vec2 offset;
} pc;

layout(location = 0) out vec4 v_color;

void main() {
    gl_Position = vec4(in_pos.xy * pc.scale + pc.offset, in_pos.z, 1.0);
    v_color = in_color;
}
