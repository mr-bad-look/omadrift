#!/usr/bin/env python3
"""Find the individual stars in an image's starlight, by shape as well as
brightness, and work out each one's footprint.

    detect_stars.py detect <detail.raw> <peaks.raw> <width> <height> <stars.csv> [--settings <name or file>]
    detect_stars.py overlay <stars.csv> <x> <y> <w> <h> <out.svg>

make-layers writes the inputs at half size: detail.raw, one byte a pixel,
the light standing above the sky behind it (0 where darker), and peaks.raw,
255 at every local maximum of it. Positions written out are full size.

A peak is a star only if it looks like one, not merely if it is bright:

- concentrated: much brighter at the peak than a few pixels out (soft
  nebula knots fall off slowly);
- round: it curves down equally in every direction (a filament or the edge
  of a cloud curves down across itself but hardly along it);
- symmetric: opposite sides match (a knot on a brightness gradient does not);
- the right width: its half-brightness radius fits the telescope's star
  image; bright stars may be broader if round and symmetric, and saturated
  ones (a flat top) are judged by their plateau.

Each star's footprint, what moves with it, comes from a median profile
around it, so neighbours in the ring don't stretch it, capped by its
brightness and kept short of the next comparable star, so a cluster stays
separate stars. Spikes are measured along the image's spike lines and kept
only where one is there.
"""
import csv
import json
import math
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import image_settings  # noqa: E402

# Spike lines, image axes, y down (see star_depths.py): Gum 31's mosaic,
# unless the image's settings (images/<name>.json) give its own.
SPIKE_ANGLES = (19, 44, 76, 101, 136, 163)
SATURATED = 240


class Plane:
    def __init__(self, path, w, h):
        self.d = open(path, "rb").read()
        self.w, self.h = w, h
        if len(self.d) != w * h:
            raise ValueError(f"{path}: {len(self.d)} bytes, expected {w}x{h}")

    def at(self, x, y):
        xi, yi = int(x + 0.5), int(y + 0.5)
        if 0 <= xi < self.w and 0 <= yi < self.h:
            return self.d[yi * self.w + xi]
        return 0


RING = 16
DIRS = [(math.cos(2 * math.pi * k / RING), math.sin(2 * math.pi * k / RING)) for k in range(RING)]


def ring(img, x, y, r):
    return [img.at(x + r * c, y + r * s) for c, s in DIRS]


def median(v):
    v = sorted(v)
    n = len(v)
    return v[n // 2] if n % 2 else (v[n // 2 - 1] + v[n // 2]) / 2


def candidates(peaks, img, floor=16):
    """Local maxima at least `floor` bright, one per star: on a saturated
    plateau every pixel is a maximum, so nearby weaker ones are dropped."""
    found = []
    d, w = peaks.d, peaks.w
    i = d.find(b"\xff")
    while i >= 0:
        y, x = divmod(i, w)
        v = img.d[i]
        if v >= floor:
            found.append((v, x, y))
        i = d.find(b"\xff", i + 1)
    found.sort(reverse=True)
    kept, cell, grid = [], 8, {}
    for v, x, y in found:
        reach = 6 if v >= SATURATED else 2.5
        gx, gy = x // cell, y // cell
        clash = False
        for ox in (-1, 0, 1):
            for oy in (-1, 0, 1):
                for kx, ky, kr in grid.get((gx + ox, gy + oy), ()):
                    if (kx - x) ** 2 + (ky - y) ** 2 <= max(reach, kr) ** 2:
                        clash = True
                        break
                if clash:
                    break
            if clash:
                break
        if not clash:
            kept.append((v, x, y))
            grid.setdefault((gx, gy), []).append((x, y, reach))
    return kept


class Profile:
    """A star's median radial profile, measured only as far out as asked."""

    def __init__(self, img, x, y, p):
        self.img, self.x, self.y = img, x, y
        self.v = [p]

    def __getitem__(self, r):
        r = min(r, 40)
        while len(self.v) <= r:
            self.v.append(median(ring(self.img, self.x, self.y, len(self.v))))
        return self.v[r]


def judge(img, x, y, p):
    """Shape measurements and the verdict for one peak. Brightness here is
    light above the sky, so a saturated star's peak is whatever the sky left
    it, not 255: saturation shows as a flat top instead."""
    prof = Profile(img, x, y, p)
    # Saturated: a true plateau. A broad soft blob is nearly flat across its
    # first pixel too, so the plateau must also end in a steep drop (below).
    flat = prof[1] >= 0.97 * p
    core = 0
    if flat:
        while core < 20 and prof[core + 1] >= 0.95 * p:
            core += 1
    half = None
    for r in range(1, 25):
        if prof[r] <= p / 2:
            a, b = prof[r - 1], prof[r]
            half = r - 1 + (a - p / 2) / max(1e-6, a - b)
            break
    if half is None:
        half = 25.0
    conc = p / (prof[core + 3] + 1)
    # Curvature along eight directions at the core's edge: a star curves down
    # in all of them, a ridge hardly along itself.
    rr = core + 1.0
    bends = []
    for k in range(8):
        a = math.pi * k / 8
        c, s = math.cos(a), math.sin(a)
        bends.append(img.at(x + rr * c, y + rr * s) + img.at(x - rr * c, y - rr * s) - 2 * img.at(x, y))
    deepest, shallowest = min(bends), max(bends)
    roundness = shallowest / deepest if deepest < 0 else (1.0 if flat else 0.0)
    # Opposite sides alike, a little way out.
    diffs, levels = [], []
    for r in (rr + 1, rr + 2):
        v = ring(img, x, y, r)
        for k in range(RING // 2):
            diffs.append(abs(v[k] - v[k + RING // 2]))
        levels.extend(v)
    asym = median(diffs) / (median(levels) + 2)

    if p < 16:
        star = False
    elif flat:
        # Saturated: a compact, symmetric plateau that falls away beyond it.
        star = p >= 30 and core <= 18 and asym <= 0.35 and prof[core + 4] <= 0.65 * p
    elif conc >= 3.5 and half <= 2.2:
        # Sharp and compact: a star, even with a neighbour spoiling its symmetry.
        star = roundness >= 0.2
    elif p >= 80:
        # Bright, with a broad halo: wider is fine if it's round and symmetric.
        star = half <= 5 and conc >= 1.25 and roundness >= 0.25 and asym <= 0.3
    else:
        star = conc >= (3.0 if p < 30 else 2.2) and half <= 3.2 and roundness >= 0.3 and asym <= 0.4
    return star, {"half": half, "core": core, "conc": conc, "round": roundness, "asym": asym, "prof": prof}


def footprint(img, x, y, p, info, others):
    """(radius, [(angle, length), ...]) in half-size pixels: how far the star's
    light reaches before fading into the sky, by a median profile; capped by
    its brightness and short of the nearest comparable neighbour."""
    prof = info["prof"]
    edge = max(3, 0.05 * p)
    r = 1
    while r < 40 and prof[r] > edge:
        r += 1
    cap = 3 + (12 if p >= SATURATED else p / 20) + info["core"]
    r = min(r + 1, cap)
    for d2, op in others:
        if op >= 0.2 * p:
            r = min(r, max(1.5 + info["core"], 0.6 * math.sqrt(d2)))
    rays = []
    if p >= 60:
        for angle in SPIKE_ANGLES:
            for direction in (angle, angle + 180):
                c, s = math.cos(math.radians(direction)), math.sin(math.radians(direction))
                along = lambda t: max(img.at(x + t * c + k * s, y + t * s - k * c) for k in (-1, 0, 1))
                # A star's own spike starts faint next to it and fades with
                # distance. Another star's spike crossing this one is as bright
                # as this star or more, and stays even along the line: not ours.
                t0 = int(r) + 2
                if along(t0) > 0.6 * p or along(t0) < 1.4 * along(t0 + 10):
                    continue
                t, quiet = t0, 0
                while t < 800 and quiet < 3:
                    quiet = quiet + 1 if along(t) < max(4, 0.05 * p) else 0
                    t += 1
                if t - quiet > r + 4:
                    rays.append((direction, t - quiet))
    return r, rays


def detect(detail_path, peaks_path, w, h, out):
    img = Plane(detail_path, w, h)
    peaks = Plane(peaks_path, w, h)
    cands = candidates(peaks, img)
    print(f"{len(cands)} peaks", file=sys.stderr, flush=True)
    judged = []
    for n, (p, x, y) in enumerate(cands):
        star, info = judge(img, x, y, p)
        judged.append((p, x, y, star, info))
        if n % 100000 == 0 and n:
            print(f"  judged {n}", file=sys.stderr, flush=True)
    # Neighbours for the footprints: accepted stars only, by grid.
    cell, grid = 32, {}
    for p, x, y, star, _ in judged:
        if star:
            grid.setdefault((x // cell, y // cell), []).append((x, y, p))
    stars = 0
    with open(out + ".tmp", "w", newline="") as f:
        wr = csv.writer(f)
        wr.writerow(["x", "y", "peak", "star", "radius", "rays", "half", "conc", "round", "asym"])
        for p, x, y, star, info in judged:
            radius, rays = 0, []
            if star:
                stars += 1
                others = []
                for ox in (-1, 0, 1):
                    for oy in (-1, 0, 1):
                        for nx, ny, np_ in grid.get((x // cell + ox, y // cell + oy), ()):
                            if (nx, ny) != (x, y):
                                others.append(((nx - x) ** 2 + (ny - y) ** 2, np_))
                radius, rays = footprint(img, x, y, p, info, others)
            # Full size: twice the half-size coordinates, at pixel centres.
            wr.writerow([2 * x + 0.5, 2 * y + 0.5, p, int(star), round(2 * radius + 2, 1),
                         json.dumps([[a, round(2 * l + 4)] for a, l in rays]) if rays else "",
                         round(info["half"], 2), round(info["conc"], 2), round(info["round"], 2), round(info["asym"], 2)])
    os.replace(out + ".tmp", out)
    print(f"{stars} stars among {len(judged)} peaks -> {out}", file=sys.stderr)


def overlay(stars_csv, x0, y0, w, h, out):
    """Accepted stars as green outlines of their footprints, rejected peaks
    as small red rings, for a full-size crop."""
    with open(out, "w") as f:
        f.write(f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}">\n')
        for r in csv.DictReader(open(stars_csv)):
            x, y = float(r["x"]) - x0, float(r["y"]) - y0
            if not (-60 <= x < w + 60 and -60 <= y < h + 60):
                continue
            if r["star"] == "1":
                f.write(f'<circle cx="{x:.1f}" cy="{y:.1f}" r="{float(r["radius"]):.1f}" fill="none" stroke="#00ff00" stroke-width="1.2"/>\n')
                for a, l in json.loads(r["rays"] or "[]"):
                    f.write(f'<line x1="{x:.1f}" y1="{y:.1f}" x2="{x + l * math.cos(math.radians(a)):.1f}" '
                            f'y2="{y + l * math.sin(math.radians(a)):.1f}" stroke="#00ff00" stroke-width="1" stroke-opacity="0.6"/>\n')
            else:
                f.write(f'<circle cx="{x:.1f}" cy="{y:.1f}" r="3" fill="none" stroke="#ff3030" stroke-width="1.2"/>\n')
        f.write("</svg>\n")


def configure(settings):
    """Take an image's particulars from its settings (image_settings.py):
    the lines its spikes lie on. Whatever it leaves out stays as built in."""
    global SPIKE_ANGLES
    if settings.get("spike_angles"):
        SPIKE_ANGLES = tuple(settings["spike_angles"])


def main(argv):
    argv = list(argv)
    if "--settings" in argv:
        i = argv.index("--settings")
        try:
            configure(image_settings.load(argv[i + 1] if i + 1 < len(argv) else None))
        except (OSError, ValueError) as e:
            print(e, file=sys.stderr)
            return 2
        del argv[i:i + 2]
    if len(argv) == 7 and argv[1] == "detect":
        detect(argv[2], argv[3], int(argv[4]), int(argv[5]), argv[6])
    elif len(argv) == 8 and argv[1] == "overlay":
        overlay(argv[2], *(int(v) for v in argv[3:7]), argv[7])
    else:
        print(__doc__, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
