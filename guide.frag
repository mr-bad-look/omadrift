#version 440

// The alignment guide: one pattern laid out on the wall the spanned screens
// share (Drift.wall), each screen drawing the part under it over its picture.
// A square grid counted from the wall's origin, the diagonals of the box
// around the screens and the two lines at 45 degrees through its centre, and
// three circles about that centre. Where two screens are placed right, every
// line carries on from one to the other; a wrong place breaks the lines at
// the edge, and a wrong size shows as squares and arcs of different sizes.
//
// Compiled at install: qsb --qt6 -o guide.frag.qsb guide.frag

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec4 rect;    // this screen on the wall: x, y, width, height, in wall units
    vec4 box;     // the box around the screens that share the picture
    float px;     // this screen's device pixels to a wall unit
    float cell;   // the side of the grid's squares, in wall units
};

// How far p is from the line through a along the unit vector u.
float fromLine(vec2 p, vec2 a, vec2 u) {
    vec2 d = p - a;
    return abs(d.x * u.y - d.y * u.x);
}

// A line's cover of this pixel: d is the distance to it in wall units, wide
// half the line's width in device pixels.
float cover(float d, float wide) {
    return clamp(wide + 0.5 - d * px, 0.0, 1.0);
}

vec4 over(vec4 under, vec3 colour, float a) {
    return vec4(colour * a, a) + under * (1.0 - a);
}

void main() {
    vec2 p = rect.xy + qt_TexCoord0 * rect.zw;
    vec2 centre = box.xy + 0.5 * box.zw;

    vec2 g = abs(fract(p / cell + 0.5) - 0.5) * cell;
    float grid = min(g.x, g.y);

    vec2 fall = normalize(box.zw);
    float slant = min(min(fromLine(p, centre, fall), fromLine(p, centre, vec2(fall.x, -fall.y))),
                      min(fromLine(p, centre, vec2(0.7071068, 0.7071068)), fromLine(p, centre, vec2(0.7071068, -0.7071068))));

    float reach = 0.5 * max(box.z, box.w);
    float r = length(p - centre);
    float ring = min(min(abs(r - 0.3 * reach), abs(r - 0.6 * reach)), abs(r - 0.9 * reach));

    // About three quarters of a wall unit wide, and never under a pixel.
    float wide = max(0.5, 0.4 * px);
    // A dark edge around every line, so that it shows on any picture.
    float edge = cover(min(grid, min(slant, ring)), wide + 1.5);

    vec4 colour = vec4(0.0, 0.0, 0.0, 0.6 * edge);
    colour = over(colour, vec3(1.0, 1.0, 1.0), 0.9 * cover(grid, wide));
    colour = over(colour, vec3(0.35, 0.9, 1.0), cover(slant, wide));
    colour = over(colour, vec3(1.0, 0.82, 0.25), cover(ring, wide));
    fragColor = colour * qt_Opacity;
}
