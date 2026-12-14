#version 450

layout(binding = 0) uniform sampler2D atlas;
layout(location = 0) in vec4 v_color;
layout(location = 1) in vec3 v_sample;
layout(location = 0) out vec4 out_color;

void main() {
    vec2 uv = v_sample.xy / textureSize(atlas, 0);
    float alpha = texture(atlas, uv).r;
    // Icons contain coverage. Glyphs encode signed distance at 21 levels per texel.
    float span = min(120.0, 21.0 * fwidth(v_sample.x));
    if (v_sample.z > 0.0) {
        alpha = clamp((255.0 * alpha - v_sample.z) / span + 0.5, 0.0, 1.0);
    }
    out_color = vec4(v_color.rgb, v_color.a * alpha);
}
