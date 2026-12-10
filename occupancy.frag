#version 440
// Where the star planes have anything in them. A plane is black nearly
// everywhere, and reading seven full-screen textures for every pixel just to
// find that out is most of what depth used to cost. This marks, for each
// 16x16 block of each plane's texture (and one texel around it, for the
// filter's reach), whether any star light is there: bit k of the red channel
// for plane k + 1. The drift's pass looks here first, in a texture small
// enough to stay in the GPU's cache. Runs only when tiles in view change.
//
// The planes' textures are filtered, so a read at the corner four texels
// share is their average: 81 reads cover a block's 18x18 texels.
//
// Compiled at install: qsb --qt6 -o occupancy.frag.qsb occupancy.frag

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec2 planeSize;       // each plane texture's size, in texels
    vec4 planesOnA;       // 1 for planes 1-4 in use
    vec4 planesOnB;       // 1 for planes 5-8 in use
};

layout(binding = 1) uniform sampler2D plane1;
layout(binding = 2) uniform sampler2D plane2;
layout(binding = 3) uniform sampler2D plane3;
layout(binding = 4) uniform sampler2D plane4;
layout(binding = 5) uniform sampler2D plane5;
layout(binding = 6) uniform sampler2D plane6;
layout(binding = 7) uniform sampler2D plane7;
layout(binding = 8) uniform sampler2D plane8;

const float BLOCK = 16.0;

float any(sampler2D tex, vec2 first) {
    float found = 0.0;
    for (int j = 0; j < 9; j++) {
        for (int i = 0; i < 9; i++) {
            vec3 c = texture(tex, (first + 2.0 * vec2(float(i), float(j))) / planeSize).rgb;
            found = max(found, max(c.r, max(c.g, c.b)));
        }
    }
    return found > 0.05 / 255.0 ? 1.0 : 0.0;
}

void main() {
    // This block's first texel, less one; the first corner is one texel in.
    vec2 block = floor(qt_TexCoord0 * planeSize / BLOCK);
    vec2 first = block * BLOCK;
    float bits = 0.0;
    if (planesOnA.x > 0.5) bits += 1.0 * any(plane1, first);
    if (planesOnA.y > 0.5) bits += 2.0 * any(plane2, first);
    if (planesOnA.z > 0.5) bits += 4.0 * any(plane3, first);
    if (planesOnA.w > 0.5) bits += 8.0 * any(plane4, first);
    if (planesOnB.x > 0.5) bits += 16.0 * any(plane5, first);
    if (planesOnB.y > 0.5) bits += 32.0 * any(plane6, first);
    if (planesOnB.z > 0.5) bits += 64.0 * any(plane7, first);
    if (planesOnB.w > 0.5) bits += 128.0 * any(plane8, first);
    fragColor = vec4(bits / 255.0, 0.0, 0.0, 1.0);
}
