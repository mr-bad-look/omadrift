#version 440
// The base layer, made ready to draw: each texel with its blacks deepened
// and converted to linear light, kept in a half-float texture. The drift's
// pass can then read it once per pixel with the GPU's own bilinear filter,
// which blends in linear light exactly as its hand-written filter did. Runs
// only when the tiles in view change, every few minutes.
//
// Compiled at install: qsb --qt6 -o prep.frag.qsb prep.frag

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    float gamma;          // 1 leaves the image alone; above 1 deepens the blacks
};

layout(binding = 1) uniform sampler2D source;

vec3 toLinear(vec3 c) {
    return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(vec3(0.04045), c));
}

// Blacker without flattening: the brightest channel m becomes m^gamma; white
// stays white, the dark sky sinks, nothing clips, and hue doesn't shift.
vec3 deepen(vec3 c) {
    if (gamma <= 1.0) return c;
    float m = max(c.r, max(c.g, c.b));
    return c * pow(max(m, 1e-6), gamma - 1.0);
}

void main() {
    fragColor = vec4(toLinear(deepen(texture(source, qt_TexCoord0).rgb)), 1.0);
}
