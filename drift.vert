#version 440
// The drift's vertex shader: the screen as a mesh of 16 px cells, and for
// each corner, which star planes have any light near it, and how far the
// nebula's relief shifts the image there.
//
// The planes slide against the screen every frame, and are black almost
// everywhere. Asking each of them at every pixel is most of what depth would
// cost; asking here, a few thousand times a frame, costs nothing. A corner
// marks a plane (1) when the plane's occupancy map (occupancy.frag) has
// light anywhere the four cells around the corner read. So across a cell
// with star light in it, all four corners are 1 and so is everything between
// them; anywhere less than 1 has none, and the fragment shader skips the
// plane there.
//
// Compiled at install, batchable as Qt Quick needs: qsb --qt6 -b -o drift.vert.qsb drift.vert

layout(location = 0) in vec4 qt_Vertex;
layout(location = 1) in vec2 qt_MultiTexCoord0;
layout(location = 0) out vec2 qt_TexCoord0;
layout(location = 1) out vec4 nearA;
layout(location = 2) out vec4 nearB;
layout(location = 3) out vec2 shiftNear;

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

layout(binding = 14) uniform sampler2D occupied;  // which 16x16 blocks of each plane hold star light
layout(binding = 15) uniform sampler2D reliefMap; // the nebula's depth map, as the fragment shader's

out gl_PerVertex { vec4 gl_Position; };

const float BLOCK = 16.0;

// Whether the plane (bit `bit` of the occupancy map: 1, 2, 4...) has star
// light anywhere the screen pixels from `first` to `last` read it. Two cells
// of the screen cover at most four blocks of a plane each way.
float lit(vec4 geom, vec4 info, vec2 first, vec2 last, float bit) {
    if (info.w < 0.5) return 0.0;
    vec2 a = floor(floor(first - info.z * dolly * (first - centre) + geom.xy - 0.5) / BLOCK);
    vec2 b = floor(floor(last - info.z * dolly * (last - centre) + geom.xy - 0.5) / BLOCK);
    vec2 lo = min(a, b), hi = max(a, b);
    vec2 scale = BLOCK / geom.zw;
    for (int j = 0; j < 4; j++) {
        for (int i = 0; i < 4; i++) {
            vec2 cell = lo + vec2(float(i), float(j));
            if (cell.x > hi.x || cell.y > hi.y) continue;
            float v = floor(textureLod(occupied, (cell + 0.5) * scale, 0.0).r * 255.0 + 0.5);
            if (mod(floor(v / bit), 2.0) > 0.5) return 1.0;
        }
    }
    return 0.0;
}

void main() {
    qt_TexCoord0 = qt_MultiTexCoord0;
    gl_Position = qt_Matrix * qt_Vertex;
    // The pixels of the four cells around this corner.
    vec2 at = qt_MultiTexCoord0 * screen;
    vec2 cell = screen / meshCells;
    vec2 first = at - cell, last = at + cell;
    // The nebula's relief shift here (see the fragment shader, which takes
    // one more step from this at every pixel).
    shiftNear = vec2(0.0);
    if (reliefAmount > 0.0) {
        vec2 move = camera - (1.0 + dolly) * (at - centre);
        for (int i = 0; i < 3; i++) {
            float r = (textureLod(reliefMap, (at + shiftNear + levelView) / levelSize, 0.0).r - 0.5) * 2.0 * reliefAmount;
            shiftNear = r * move;
        }
    }
    nearA = vec4(lit(plane1Geom, plane1Info, first, last, 1.0), lit(plane2Geom, plane2Info, first, last, 2.0),
                 lit(plane3Geom, plane3Info, first, last, 4.0), lit(plane4Geom, plane4Info, first, last, 8.0));
    nearB = vec4(lit(plane5Geom, plane5Info, first, last, 16.0), lit(plane6Geom, plane6Info, first, last, 32.0),
                 lit(plane7Geom, plane7Info, first, last, 64.0), lit(plane8Geom, plane8Info, first, last, 128.0));
}
