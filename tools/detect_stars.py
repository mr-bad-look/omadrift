#!/usr/bin/env python3
"""Find the individual stars in an image's starlight, by shape as well as
brightness, and work out each one's footprint.

    detect_stars.py detect <detail.raw> <peaks.raw> <width> <height> <stars.csv>
                    [--settings <name or file>] [--light <picture.raw> <width> <height>] [--anchors <gaia.csv>]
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
# Tuning (image_settings.DETECT): the built-in values, unless the image's
# settings give its own.
T = dict(image_settings.DETECT)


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
        while core < T["flat_core_max"] + 2 and prof[core + 1] >= 0.95 * p:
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
        star = p >= 30 and core <= T["flat_core_max"] and asym <= T["flat_asym_max"] and prof[core + 4] <= T["flat_fall"] * p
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


# ---------- Footprints for broad, structured star images ----------
#
# Used where the image's settings say "footprint": "settled". A telescope
# with a finer pixel scale and a segmented mirror (Webb) draws each star as a
# saturated core in a halo of petals, with long thin spikes that fade away
# smoothly. The light above a sky estimate, shrunk, is then no good for three
# things, which are taken from the picture itself at full size: where the
# star's centre is, how far out its halo reaches, and where each spike ends.

def bilinear(img, x, y):
    x0, y0 = math.floor(x), math.floor(y)
    if not (0 <= x0 < img.w - 1 and 0 <= y0 < img.h - 1):
        return img.at(x, y)
    fx, fy = x - x0, y - y0
    d, i = img.d, y0 * img.w + x0
    return (d[i] * (1 - fx) + d[i + 1] * fx) * (1 - fy) + (d[i + img.w] * (1 - fx) + d[i + img.w + 1] * fx) * fy


def plateau(light, x, y, reach=3, limit=90):
    """The centre and size of the bright top a star has near (x, y): the
    brightest pixel within `reach`, and the centroid of the pixels joined to
    it that are nearly as bright (a saturated core is a flat disc, and any of
    its pixels may be the one found). Returns (cx, cy, radius, brightness)."""
    best, bx, by = -1, int(x), int(y)
    span = int(math.ceil(reach))
    for yy in range(int(y) - span, int(y) + span + 1):
        for xx in range(int(x) - span, int(x) + span + 1):
            if (xx - x) ** 2 + (yy - y) ** 2 <= (reach + 0.5) ** 2 and 0 <= xx < light.w and 0 <= yy < light.h:
                v = light.d[yy * light.w + xx]
                if v > best:
                    best, bx, by = v, xx, yy
    if best < 0:
        return x, y, 0.0, 0
    floor = 0.93 * best
    seen, todo, sx, sy = {(bx, by)}, [(bx, by)], 0, 0
    while todo:
        cx, cy = todo.pop()
        sx += cx
        sy += cy
        for nx, ny in ((cx + 1, cy), (cx - 1, cy), (cx, cy + 1), (cx, cy - 1)):
            if ((nx, ny) not in seen and abs(nx - bx) <= limit and abs(ny - by) <= limit
                    and 0 <= nx < light.w and 0 <= ny < light.h and light.d[ny * light.w + nx] >= floor):
                seen.add((nx, ny))
                todo.append((nx, ny))
    n = len(seen)
    return sx / n, sy / n, math.sqrt(n / math.pi), best


def off_spikes(angle, margin):
    """Whether a direction (degrees) is at least `margin` away from every spike line."""
    for line in SPIKE_ANGLES:
        d = (angle - line) % 180
        if min(d, 180 - d) < margin:
            return False
    return True


class Halo:
    """A star's halo by rings of the picture's own brightness, between the
    spike lines: the median of each ring, which a neighbour in it doesn't move."""

    def __init__(self, light, x, y):
        self.light, self.x, self.y = light, x, y
        self.v = {}

    def ring(self, r):
        n = min(120, max(24, int(2 * math.pi * r)))
        out = []
        for k in range(n):
            a = 360.0 * k / n
            if off_spikes(a, 9):
                out.append(self.light.at(self.x + r * math.cos(math.radians(a)), self.y + r * math.sin(math.radians(a))))
        return out

    def __getitem__(self, r):
        if r not in self.v:
            self.v[r] = median(self.ring(r))
        return self.v[r]

    def crossing(self, level, reach):
        """(radius, sky): how far out the halo stands `level` above the sky
        around it, between rings, and that sky: the rings three to four times
        as far out, where the star's light is long gone. The sky is not
        known until the radius is, so the two settle each other. None if the
        halo never comes down to it within `reach`: too large a star."""
        sky = None
        radius = None
        for _ in range(4):
            if sky is None:
                far = range(min(40, reach // 2), min(60, reach // 2 + 20), 2)
            else:
                far = range(int(3 * radius) + 4, int(4 * radius) + 8, 2)
            if far[-1] > reach:
                return None
            sky = median([self[q] for q in far])
            before = self[1]
            if before - sky <= level:
                return None            # no brighter than that at all
            found = None
            for r in range(2, reach):
                now = self[r]
                if now - sky <= level:
                    found = r - 1 + (before - sky - level) / max(1e-6, before - now)
                    break
                before = now
            if found is None:
                return None
            if radius is not None and abs(found - radius) < 0.25:
                return found, sky
            radius = found
        return radius, sky

    def rough(self, r):
        """How uneven the sky just outside the halo is: the spread of the
        picture between the spike lines from r to one and a half times r,
        its 15th to its 85th percentile. Calm sky can be put back where the
        star was; a cloud's rim, or another star's halo, cannot."""
        values = []
        q = r + 2.0
        while q <= 1.5 * r + 6:
            values.extend(self.ring(q))
            q += 2.0
        values.sort()
        return values[int(0.85 * (len(values) - 1))] - values[int(0.15 * (len(values) - 1))] if values else 0


def spike_end(light, x, y, direction, start, reach, edge):
    """Where a spike along `direction` ends, from `start`: the line's
    brightness against the sky on both sides of it, the median over a short
    stretch so that a small star on the line or beside it doesn't decide,
    until that falls below `edge`. Returns the length, or 0 where there is
    no spike beyond `start`."""
    c, s = math.cos(math.radians(direction)), math.sin(math.radians(direction))
    excess = {}

    def over(t):
        if t not in excess:
            px, py = x + t * c, y + t * s
            line = [bilinear(light, px + k * s, py - k * c) for k in (-1, 0, 1)]
            flank = [bilinear(light, px + k * s, py - k * c) for k in (-10, -8, -6, 6, 8, 10)]
            excess[t] = sum(line) / len(line) - sum(flank) / len(flank)
        return excess[t]

    t = int(start)
    while t < reach:
        px, py = x + (t + 16) * c, y + (t + 16) * s
        if not (12 <= px < light.w - 12 and 12 <= py < light.h - 12):
            break
        if median([over(q) for q in range(t, t + 16, 2)]) < edge:
            break
        t += 2
    return t if t > start + 2 else 0


def read_anchors(path):
    """Positions (full size) of stars known to be there."""
    out = []
    with open(path, newline="") as f:
        for row in csv.DictReader(f):
            try:
                out.append((float(row["x"]), float(row["y"])))
            except (KeyError, ValueError):
                continue
    return out


def detect_settled(img, peaks, light, anchors, out):
    """Stars for an image of broad, structured star images. `light` is the
    picture at full size. Stars already known to be there (`anchors`: the
    Gaia stars) are taken as stars without being judged, since a saturated
    core in a halo of petals fails the shape tests made for point-like
    stars; every other peak is judged as usual. A star with a halo (a known
    one, or one bright enough) has its centre from its bright top's
    centroid, its radius from how far out its halo stands clear of the sky,
    and its spikes measured against their flanks; a faint one keeps the
    usual footprint. Positions and sizes written are full size."""
    scale = T["detect_scale"]
    level, factor = T["halo_level"], T["halo_factor"]
    cands = candidates(peaks, img)
    print(f"{len(cands)} peaks", file=sys.stderr, flush=True)
    cell, grid, stars = 64, {}, []

    def full(v):
        return scale * v + (scale - 1) / 2

    def taken(x, y):
        """A star already listed whose bright top covers (x, y), full size."""
        for ox in (-1, 0, 1):
            for oy in (-1, 0, 1):
                for st in grid.get((int(x // cell) + ox, int(y // cell) + oy), ()):
                    if (st["x"] - x) ** 2 + (st["y"] - y) ** 2 <= (st["core"] + scale + 2) ** 2:
                        return st
        return None

    def add(st):
        stars.append(st)
        reach = st["core"] + scale + 2
        for gx in range(int((st["x"] - reach) // cell), int((st["x"] + reach) // cell) + 1):
            for gy in range(int((st["y"] - reach) // cell), int((st["y"] + reach) // cell) + 1):
                grid.setdefault((gx, gy), []).append(st)
        return st

    def above_sky(x, y):
        dx, dy = (x - (scale - 1) / 2) / scale, (y - (scale - 1) / 2) / scale
        return max(img.at(dx + ox, dy + oy) for ox in (-1, 0, 1) for oy in (-1, 0, 1))

    for ax, ay in anchors:
        if not (0 <= ax < light.w and 0 <= ay < light.h):
            continue
        cx, cy, core, top = plateau(light, ax, ay, reach=T["match_radius"])
        if not taken(cx, cy):
            add({"x": cx, "y": cy, "p": above_sky(cx, cy), "core": core, "anchor": True, "halo": True, "info": None})
    anchored = len(stars)
    rejected = []
    for p, x, y in cands:
        fx, fy = full(x), full(y)
        if taken(fx, fy):
            continue        # part of a star already listed: its saturated core
        star, info = judge(img, x, y, p)
        if not star and p >= T["sure_peak"]:
            # Bright, with a saturated top of a star's size: a star whatever
            # its shape, most often one pressed against a brighter neighbour.
            cx, cy, core, top = plateau(light, fx, fy, reach=scale)
            star = top >= 240 and 1.5 <= core <= 30
        if not star:
            rejected.append((p, x, y, info))
        elif p >= T["spikes_from"]:
            cx, cy, core, top = plateau(light, fx, fy, reach=scale)
            if not taken(cx, cy):
                add({"x": cx, "y": cy, "p": p, "core": core, "anchor": False, "halo": True, "info": info})
        else:
            add({"x": fx, "y": fy, "p": p, "core": 0.0, "anchor": False, "halo": False, "info": info, "at": (x, y)})
    print(f"{anchored} known stars, {len(stars) - anchored} more by shape", file=sys.stderr, flush=True)

    # Footprints. Neighbours by grid, for keeping short of a comparable star.
    ncell, near = 128, {}
    for st in stars:
        near.setdefault((int(st["x"] // ncell), int(st["y"] // ncell)), []).append(st)

    def neighbours(st):
        for ox in (-1, 0, 1):
            for oy in (-1, 0, 1):
                for other in near.get((int(st["x"] // ncell) + ox, int(st["y"] // ncell) + oy), ()):
                    if other is not st:
                        yield other

    for st in stars:
        x, y, p = st["x"], st["y"], st["p"]
        st["rays"], st["rough"], st["settled"], st["sky"] = [], 0, True, 0
        if not st["halo"]:
            dx, dy = st["at"]
            others = [(((o["x"] - x) / scale) ** 2 + ((o["y"] - y) / scale) ** 2, o["p"]) for o in neighbours(st)]
            r, _ = footprint(img, dx, dy, p, st["info"], others)
            st["radius"] = scale * r + 2
            continue
        halo = Halo(light, x, y)
        found = halo.crossing(level, T["halo_reach"])
        if found is None:
            # Too large to measure (or too faint to have a halo to speak
            # of): it stays put, but its spikes are still wanted, for the
            # stars they pass over.
            st["settled"] = False
            r = max(st["core"] * 6, 12.0)
        else:
            r = factor * found[0] + 2
            st["sky"] = found[1]
            if not st["anchor"]:
                for other in neighbours(st):
                    if other["p"] >= 0.2 * p:
                        d = math.hypot(other["x"] - x, other["y"] - y)
                        r = min(r, max(st["core"] + 6, 0.6 * d))
            st["rough"] = halo.rough(r)
        st["radius"] = r
        for angle in SPIKE_ANGLES:
            for direction in (angle, angle + 180):
                length = spike_end(light, x, y, direction, r, T["spike_reach"], T["spike_edge"])
                if length:
                    st["rays"].append((direction, length))
    with open(out + ".tmp", "w", newline="") as f:
        wr = csv.writer(f)
        wr.writerow(["x", "y", "peak", "star", "radius", "rays", "half", "conc", "round", "asym",
                     "core", "anchor", "settled", "rough", "sky"])
        for st in stars:
            info = st["info"] or {}
            wr.writerow([round(st["x"], 1), round(st["y"], 1), st["p"], 1, round(st["radius"], 1),
                         json.dumps([[a, round(l)] for a, l in st["rays"]]) if st["rays"] else "",
                         round(info.get("half", 0), 2), round(info.get("conc", 0), 2), round(info.get("round", 0), 2),
                         round(info.get("asym", 0), 2), round(st["core"], 1), int(st["anchor"]), int(st["settled"]),
                         st["rough"], st["sky"]])
        for p, x, y, info in rejected:
            wr.writerow([full(x), full(y), p, 0, 2, "",
                         round(info["half"], 2), round(info["conc"], 2), round(info["round"], 2), round(info["asym"], 2), 0, 0, 0, 0, 0])
    os.replace(out + ".tmp", out)
    print(f"{len(stars)} stars among {len(cands)} peaks -> {out}", file=sys.stderr)


def detect(detail_path, peaks_path, w, h, out, light=None, anchors_path=None):
    img = Plane(detail_path, w, h)
    peaks = Plane(peaks_path, w, h)
    if T["footprint"] == "settled":
        if not light:
            raise ValueError('"footprint": "settled" needs the picture itself: --light <raw> <width> <height>')
        anchors = read_anchors(anchors_path) if anchors_path else []
        return detect_settled(img, peaks, Plane(*light), anchors, out)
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
    scale = T["detect_scale"]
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
            wr.writerow([scale * x + (scale - 1) / 2, scale * y + (scale - 1) / 2, p, int(star), round(scale * radius + 2, 1),
                         json.dumps([[a, round(scale * l + 4)] for a, l in rays]) if rays else "",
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
    global SPIKE_ANGLES, T
    if settings.get("spike_angles"):
        SPIKE_ANGLES = tuple(settings["spike_angles"])
    T = image_settings.tuning(settings)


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
    light = anchors = None
    try:
        if "--light" in argv:
            i = argv.index("--light")
            light = (argv[i + 1], int(argv[i + 2]), int(argv[i + 3]))
            del argv[i:i + 4]
        if "--anchors" in argv:
            i = argv.index("--anchors")
            anchors = argv[i + 1]
            del argv[i:i + 2]
    except (IndexError, ValueError):
        print(__doc__, file=sys.stderr)
        return 2
    if len(argv) == 7 and argv[1] == "detect":
        detect(argv[2], argv[3], int(argv[4]), int(argv[5]), argv[6], light, anchors)
    elif len(argv) == 8 and argv[1] == "overlay":
        overlay(argv[2], *(int(v) for v in argv[3:7]), argv[7])
    else:
        print(__doc__, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
