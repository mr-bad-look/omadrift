#version 440
// The drift background's one full-screen pass.
//
// Flat: the plain image. With depth (make-layers): a base layer, the nebula
// with the stars at its own distance, and up to eight planes of stars, each a
// band of real distances (Gaia). The pan is the camera travelling sideways,
// and everything moves as it would: each plane slides against the nebula at
// its own rate, already in its texture's origin; the nebula's own relief
// gives it perspective about the screen's centre, so its nearer parts pass
// a little faster too; stars behind the nebula dim as they slide behind its
// dust. A small camera loop and a slow dolly keep things moving when the view
// holds still. The stars' light is added on top of the base's.
//
// The view sits between pixels almost all the time, so every screen pixel is
// a blend of four texels. Blending stored values directly, or deepening the
// blacks after blending, makes a one-pixel star lose up to half its light
// whenever it straddles two pixels, and small stars pulse as they glide. So
// blacks are deepened texel by texel, the blend happens in linear light, and
// each star's light is measured against the sky behind it. A star then
// carries the same light at every sub-pixel position.
//
// Cost: this runs for every pixel of the screen, every frame, so nearly all
// of it is done ahead. The base arrives already deepened and in linear light
// (prep.frag), and one filtered read of it is the whole blend. The star
// planes are black almost everywhere; the vertex shader (drift.vert) works
// out, for each 16 px cell of the screen, which planes have any light near
// it, so only pixels near a star read a plane at all.
//
// Compiled at install: qsb --qt6 -o drift.frag.qsb drift.frag

layout(location = 0) in vec2 qt_TexCoord0;
// 1 across a cell of the screen's mesh where the plane may have star light
// there (planes 1-4, 5-8); less than 1 where it has none.
layout(location = 1) in vec4 nearA;
layout(location = 2) in vec4 nearB;
// The nebula's relief shift as worked out at the mesh's corners, to start from.
layout(location = 3) in vec2 shiftNear;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec2 screen;          // the window, in pixels of the level drawn: its physical pixels,
                          // or more of them where the level is drawn smaller than it is
    vec2 baseSize;        // the base texture's size, in texels
    // What changes on every redraw, as three matrices so the shell sets three
    // values a frame and not twenty (names below). perFrame's columns: where
    // the screen's top-left falls in the base's texture (xy, texels) and in
    // the whole image (zw, level pixels); then the camera's loop (xy, pixels
    // per unit of factor) and its dolly (z, scale change per unit of factor).
    mat4 perFrame;
    // A column a plane (1-4, 5-8): xy where the screen's top-left falls in
    // its texture, zw where it falls in the plane's whole image (level
    // pixels, wrapped).
    mat4 planesA;
    mat4 planesB;
    vec2 planeSize;       // every plane's texture, in texels
    vec4 factorsA;        // each plane's factor (negative behind the nebula)
    vec4 factorsB;
    vec4 planesOnA;       // 1 for each plane in use
    vec4 planesOnB;
    float reliefAmount;   // the factor of the nebula's nearest parts (its farthest, minus that)
    float dustOn;         // 1 when the dust map is loaded
    vec2 levelSize;       // the whole image at this level, in pixels
    vec2 wrapSize;        // the planes wrap around after this many level pixels
    vec2 meshCells;       // the mesh's cells across and down
    // The point the dolly and the nebula's relief work about, in pixels from
    // the window's corner: its middle, or, for a screen sharing the picture
    // with others, the middle of them all (which may lie off this screen).
    vec2 centre;
};

#define baseOrigin perFrame[0].xy
#define levelView perFrame[0].zw
#define camera perFrame[1].xy
#define dolly perFrame[1].z
// Per plane, Geom: xy where the screen's top-left falls in its texture, zw
// the texture's size. Info: xy the same in the plane's whole image, z its
// factor, w 1 when in use.
#define plane1Geom vec4(planesA[0].xy, planeSize)
#define plane1Info vec4(planesA[0].zw, factorsA.x, planesOnA.x)
#define plane2Geom vec4(planesA[1].xy, planeSize)
#define plane2Info vec4(planesA[1].zw, factorsA.y, planesOnA.y)
#define plane3Geom vec4(planesA[2].xy, planeSize)
#define plane3Info vec4(planesA[2].zw, factorsA.z, planesOnA.z)
#define plane4Geom vec4(planesA[3].xy, planeSize)
#define plane4Info vec4(planesA[3].zw, factorsA.w, planesOnA.w)
#define plane5Geom vec4(planesB[0].xy, planeSize)
#define plane5Info vec4(planesB[0].zw, factorsB.x, planesOnB.x)
#define plane6Geom vec4(planesB[1].xy, planeSize)
#define plane6Info vec4(planesB[1].zw, factorsB.y, planesOnB.y)
#define plane7Geom vec4(planesB[2].xy, planeSize)
#define plane7Info vec4(planesB[2].zw, factorsB.z, planesOnB.z)
#define plane8Geom vec4(planesB[3].xy, planeSize)
#define plane8Info vec4(planesB[3].zw, factorsB.w, planesOnB.w)

layout(binding = 1) uniform sampler2D base;       // the tiles as stored, read texel by texel
layout(binding = 2) uniform sampler2D relief;
layout(binding = 3) uniform sampler2D dust;
layout(binding = 4) uniform sampler2D plane1;
layout(binding = 5) uniform sampler2D plane2;
layout(binding = 6) uniform sampler2D plane3;
layout(binding = 7) uniform sampler2D plane4;
layout(binding = 8) uniform sampler2D plane5;
layout(binding = 9) uniform sampler2D plane6;
layout(binding = 10) uniform sampler2D plane7;
layout(binding = 11) uniform sampler2D plane8;
layout(binding = 12) uniform sampler2D ready;     // the base, deepened, in linear light, filtered

const float BLOCK = 16.0;

vec3 toLinear(vec3 c) {
    return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(vec3(0.04045), c));
}

vec3 toEncoded(vec3 l) {
    return mix(l * 12.92, 1.055 * pow(l, vec3(1.0 / 2.4)) - 0.055, step(vec3(0.0031308), l));
}

vec3 blend(vec3 a, vec3 b, vec3 c, vec3 d, vec2 f) {
    return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

// The base as stored at texel-space point p (centres at k + 0.5), its four
// texels read exactly at their centres and blended: the sky a star sits on.
vec3 skyAt(vec2 p) {
    vec2 q = p - 0.5;
    vec2 i = floor(q);
    vec2 f = q - i;
    vec2 t = (i + 0.5) / baseSize;
    vec2 d = 1.0 / baseSize;
    return blend(texture(base, t).rgb, texture(base, t + vec2(d.x, 0.0)).rgb,
                 texture(base, t + vec2(0.0, d.y)).rgb, texture(base, t + d).rgb, f);
}

// Whether a star plane has any light at texel-space point p. Even near a
// star most of a plane is black: one filtered read at the corner the four
// texels around p share gives their average, and black there means nothing
// to add.
bool hasLight(sampler2D tex, vec2 p, vec2 size) {
    vec3 any = texture(tex, (floor(p - 0.5) + 1.0) / size).rgb;
    return max(any.r, max(any.g, any.b)) >= 0.05 / 255.0;
}

// A star plane's light at texel-space point p, on top of the sky beneath it,
// in linear light: its four texels read exactly at their centres.
vec3 starLight(sampler2D tex, vec2 p, vec2 size, vec3 sky, vec3 skyLight) {
    vec2 q = p - 0.5;
    vec2 i = floor(q);
    vec2 f = q - i;
    vec2 t = (i + 0.5) / size;
    vec2 d = 1.0 / size;
    vec3 a = texture(tex, t).rgb;
    vec3 b = texture(tex, t + vec2(d.x, 0.0)).rgb;
    vec3 c = texture(tex, t + vec2(0.0, d.y)).rgb;
    vec3 e = texture(tex, t + d).rgb;
    return blend(toLinear(min(sky + a, vec3(1.0))) - skyLight,
                 toLinear(min(sky + b, vec3(1.0))) - skyLight,
                 toLinear(min(sky + c, vec3(1.0))) - skyLight,
                 toLinear(min(sky + e, vec3(1.0))) - skyLight, f);
}

// The share of light the dust lets through at a point of the whole image.
float through(vec2 levelPoint) {
    return texture(dust, levelPoint / levelSize).r;
}

// Where plane k is read for screen pixel px, in its texture's texels. The
// dolly is per pixel, so it is applied here; the travel and the loop are in
// the plane's origin already.
vec2 planePoint(vec4 geom, vec4 info, vec2 px, vec2 fromCentre) {
    return px - info.z * dolly * fromCentre + geom.xy;
}

// One plane's light. A plane behind the nebula is seen through its dust: a
// star photographed through little dust that slides behind a thick lane
// fades, and comes back as it slides out. `here` is the point of the image
// under this pixel.
vec3 planeLight(sampler2D tex, vec4 geom, vec4 info, vec2 p, vec3 sky, vec3 skyLight, vec2 here) {
    vec3 l = starLight(tex, p, geom.zw, sky, skyLight);
    if (info.z < 0.0 && dustOn > 0.5 && max(l.r, max(l.g, l.b)) > 0.0) {
        vec2 was = mod(p - geom.xy + info.xy, wrapSize);   // where this light was photographed
        l *= clamp(through(here) / max(through(was), 0.05), 0.0, 1.5);
    }
    return l;
}

void main() {
    vec2 px = qt_TexCoord0 * screen;
    vec2 fromCentre = px - centre;

    // The nebula's relief: a part at relief r sits r nearer than the nebula,
    // so it is seen magnified by r about the screen's centre (and passes by
    // a little faster as the view travels), and follows the loop and dolly
    // by r. Where that part lies depends on r there, which takes a few steps
    // to settle. The vertex shader has taken them at the mesh's corners; the
    // depth map is smooth, so from that start one step here lands on it.
    vec2 shift = vec2(0.0);
    if (reliefAmount > 0.0) {
        vec2 move = camera - (1.0 + dolly) * fromCentre;
        float r = (texture(relief, (px + shiftNear + levelView) / levelSize).r - 0.5) * 2.0 * reliefAmount;
        shift = r * move;
    }

    // The base: already deepened and in linear light, so the GPU's bilinear
    // filter is the whole blend.
    vec2 basePoint = px + shift + baseOrigin;
    vec3 light = texture(ready, basePoint / baseSize).rgb;

    // The planes: only those with star light in this cell of the screen, and
    // of those only where this pixel has any. The sky under a star (the base
    // as stored, which its light is measured against, so that stars keep
    // their own light while the sky around them sinks) is read at the first
    // plane that needs it.
    const float NEAR = 0.999;
    if (max(max(max(nearA.x, nearA.y), max(nearA.z, nearA.w)), max(max(nearB.x, nearB.y), max(nearB.z, nearB.w))) > NEAR) {
        bool haveSky = false;
        vec3 sky = vec3(0.0), skyLight = vec3(0.0);
        vec2 here = px + shift + levelView;
        vec2 p;
#define PLANE(near, tex, geom, info) \
        if (near > NEAR) { \
            p = planePoint(geom, info, px, fromCentre); \
            if (hasLight(tex, p, geom.zw)) { \
                if (!haveSky) { sky = skyAt(basePoint); skyLight = toLinear(sky); haveSky = true; } \
                light += planeLight(tex, geom, info, p, sky, skyLight, here); \
            } \
        }
        PLANE(nearA.x, plane1, plane1Geom, plane1Info)
        PLANE(nearA.y, plane2, plane2Geom, plane2Info)
        PLANE(nearA.z, plane3, plane3Geom, plane3Info)
        PLANE(nearA.w, plane4, plane4Geom, plane4Info)
        PLANE(nearB.x, plane5, plane5Geom, plane5Info)
        PLANE(nearB.y, plane6, plane6Geom, plane6Info)
        PLANE(nearB.z, plane7, plane7Geom, plane7Info)
        PLANE(nearB.w, plane8, plane8Geom, plane8Info)
    }

    fragColor = vec4(toEncoded(clamp(light, 0.0, 1.0)), 1.0) * qt_Opacity;
}
