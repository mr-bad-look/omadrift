#!/usr/bin/env python3
"""Stars in an astronomical image, with their real distances, for the drift's
depth effect.

    star_depths.py fetch <image.tif> <stars.csv> [--mag 19]
    star_depths.py check <stars.csv> <plain pyramid .dzi>
    star_depths.py planes <image.tif> <gaia.csv> <detected.csv> <out-prefix> [--report <stars.csv>]
    star_depths.py dust <detected.csv> <width> <height> <out.pgm>

What is particular to one image (its subject's distance where the image
doesn't say, the lines its spikes lie on, tuning) comes from
images/<name>.json (image_settings.py), found by the name its files go by
(<name>-gaia.csv, the planes prefix) or given as --settings <name or file>.

`fetch` reads where the image sits on the sky from its AVM metadata (the
Spatial.* tags astronomy outreach images carry), asks ESA's Gaia archive for
every star in that field down to magnitude --mag, with the Bailer-Jones
distance estimates, and writes each star's pixel position, magnitude and
distance. Only the field's public sky coordinates are sent. A dense field
takes a few minutes: it goes in patches the archive answers quickly.

`check` looks at the brightest of those stars in the image itself: a star
should sit on a bright peak at the position worked out for it. It reports how
many do and by how far they miss, which shows whether the sky mapping is right.

`planes` matches the Gaia stars to the stars detect_stars.py found in the
image, sorts the matched ones into bands by how fast they would slide past
the nebula, and writes, for make-layers, <out-prefix>-planes-NN.svg (each
moving star's footprint, labelled 1, 2, 3... in the red channel, nearer bands
drawn over farther ones, the base cleared along its spikes (128), and
neighbours that stay put cut back out; one file per 2048 px strip of the
image, top to bottom) and <out-prefix>-depth.json (each band's rate, and how
many strips).

The rate is real perspective. Travelling sideways past the nebula, whatever
sits at distance Z slides across the view Zn / Z times as fast as the nebula
at Zn (the image's avm:Distance), so against the nebula it moves at
Zn / Z - 1 times the pan: 0 for a star at the nebula, 1 at half its distance,
-0.5 at twice it (behind, so it lags). Each star takes the end of its
distance range nearer the nebula, so it moves only as fast as Gaia is sure
of; stars whose range spans the nebula, slower than MIN_RATE, or without a
distance stay in the nebula layer. The very nearest are capped at MAX_RATE.

`dust` maps how much dust lies in front of the background stars, from how
many of them the image shows: where dust is thick, fewer shine through
(star counts, the oldest way of mapping dust). It writes the share of light
let through, 255 for clear sky, as a small greyscale map, one pixel per
DUST_CELL image pixels, for stars behind the nebula to fade as they pass
behind dust.
"""
import base64
import csv
import http.client
import io
import json
import math
import os
import re
import subprocess
import sys
import time
import urllib.parse
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import image_settings  # noqa: E402

TAP = "https://gea.esac.esa.int/tap-server/tap"
# Tuning (image_settings.DETECT): the built-in values, unless the image's
# settings give its own.
T = dict(image_settings.DETECT)


# ---------- Where the image sits on the sky ----------

def image_xmp(image):
    """The image's XMP metadata as text, "" if it can't be had: from vips,
    which reads it out of any format it opens, else tiffinfo for a TIFF."""
    try:
        done = subprocess.run(["vipsheader", "-f", "xmp-data", image], capture_output=True)
        text = base64.b64decode(done.stdout, validate=False).decode("utf-8", "replace") if done.returncode == 0 else ""
        if "<" in text:
            return text
    except (OSError, ValueError):
        pass
    try:
        return subprocess.run(["tiffinfo", image], capture_output=True, text=True, errors="replace").stdout
    except OSError:
        return ""


def avm_from(text):
    """The AVM Spatial.* values in XMP text, as lists of strings. XMP may
    write a single value either as an element or as an attribute of the
    description (avm:Spatial.Rotation="..."); both are read, the element
    first."""
    tags = {}
    for name in ("ReferenceValue", "ReferenceDimension", "ReferencePixel", "CDMatrix", "Scale", "Rotation", "CoordsystemProjection"):
        m = re.search(r"<avm:Spatial\.%s>(.*?)</avm:Spatial\.%s>" % (name, name), text, re.S)
        if m:
            items = re.findall(r"<rdf:li>([^<]*)</rdf:li>", m.group(1))
            tags[name] = items or [m.group(1).strip()]
            continue
        m = re.search(r"""\bavm:Spatial\.%s\s*=\s*(?:"([^"]*)"|'([^']*)')""" % name, text)
        if m:
            value = (m.group(1) if m.group(1) is not None else m.group(2)).strip()
            # A list written into one attribute: separated by commas, semicolons or spaces.
            tags[name] = [v for v in re.split(r"[;,\s]+", value) if v] or [value]
    return tags


def avm_tags(image):
    """The AVM Spatial.* values from the image's XMP, as lists of strings."""
    return avm_from(image_xmp(image))


class Wcs:
    """A gnomonic (TAN) sky mapping. Pixels here are 0-based from the image's
    top-left, as stored; AVM and FITS count 1-based from the bottom-left."""

    def __init__(self, tags):
        if tags.get("CoordsystemProjection", ["TAN"])[0] != "TAN":
            raise ValueError("only TAN projections are handled")
        self.ra0, self.dec0 = (math.radians(float(v)) for v in tags["ReferenceValue"])
        self.width, self.height = (int(float(v)) for v in tags["ReferenceDimension"])
        self.crpix1, self.crpix2 = (float(v) for v in tags["ReferencePixel"])
        if "CDMatrix" in tags and len(tags["CDMatrix"]) == 4:
            self.cd = [float(v) for v in tags["CDMatrix"]]
        else:
            s1, s2 = (float(v) for v in tags["Scale"])
            rho = math.radians(float(tags["Rotation"][0]))
            self.cd = [s1 * math.cos(rho), -s2 * math.sin(rho), s1 * math.sin(rho), s2 * math.cos(rho)]
        a, b, c, d = self.cd
        det = a * d - b * c
        self.inv = [d / det, -b / det, -c / det, a / det]

    def to_sky(self, x, y):
        fx, fy = x + 1 - self.crpix1, (self.height - y) - self.crpix2
        a, b, c, d = self.cd
        xi, eta = math.radians(a * fx + b * fy), math.radians(c * fx + d * fy)
        rho = math.hypot(xi, eta)
        if rho == 0:
            return math.degrees(self.ra0), math.degrees(self.dec0)
        cc = math.atan(rho)
        dec = math.asin(math.cos(cc) * math.sin(self.dec0) + eta * math.sin(cc) * math.cos(self.dec0) / rho)
        ra = self.ra0 + math.atan2(xi * math.sin(cc), rho * math.cos(self.dec0) * math.cos(cc) - eta * math.sin(self.dec0) * math.sin(cc))
        return math.degrees(ra) % 360, math.degrees(dec)

    def to_pixel(self, ra, dec):
        ra, dec = math.radians(ra), math.radians(dec)
        cosc = math.sin(self.dec0) * math.sin(dec) + math.cos(self.dec0) * math.cos(dec) * math.cos(ra - self.ra0)
        xi = math.degrees(math.cos(dec) * math.sin(ra - self.ra0) / cosc)
        eta = math.degrees((math.cos(self.dec0) * math.sin(dec) - math.sin(self.dec0) * math.cos(dec) * math.cos(ra - self.ra0)) / cosc)
        a, b, c, d = self.inv
        fx, fy = a * xi + b * eta, c * xi + d * eta
        return fx + self.crpix1 - 1, self.height - (fy + self.crpix2)


# ---------- Gaia ----------

def gaia_patch(ra, dec, radius, mag):
    """One patch of sky from the Gaia archive. A single query for the whole
    field times out (a dense stretch of the Milky Way: about 50,000 stars), so
    the field is asked for in overlapping patches small enough to answer in
    seconds."""
    query = (
        "SELECT g.source_id, g.ra, g.dec, g.phot_g_mean_mag, g.parallax_over_error, "
        "d.r_med_geo, d.r_lo_geo, d.r_hi_geo, d.r_med_photogeo, d.r_lo_photogeo, d.r_hi_photogeo "
        "FROM gaiadr3.gaia_source AS g LEFT OUTER JOIN external.gaiaedr3_distance AS d ON d.source_id = g.source_id "
        f"WHERE 1 = CONTAINS(POINT(g.ra, g.dec), CIRCLE({ra:.6f}, {dec:.6f}, {radius:.5f})) "
        f"AND g.phot_g_mean_mag < {mag}")
    data = urllib.parse.urlencode({"REQUEST": "doQuery", "LANG": "ADQL", "FORMAT": "csv", "QUERY": query}).encode()
    last = None
    tries = 6
    for attempt in range(tries):
        try:
            with urllib.request.urlopen(urllib.request.Request(TAP + "/sync", data=data), timeout=170) as r:
                body = r.read().decode()
            if body.startswith("source_id"):
                rows = list(csv.DictReader(io.StringIO(body)))
                if rows or attempt == tries - 1:
                    if not rows:
                        print(f"  no stars in the patch at RA {ra:.4f} Dec {dec:.4f} after {tries} tries; "
                              "carrying on without it", file=sys.stderr, flush=True)
                    return rows
                last = "an empty answer"   # the archive sometimes answers a busy moment with no rows
            else:
                last = re.sub(r"\s+", " ", body)[:300]
        except (OSError, http.client.HTTPException, UnicodeDecodeError) as e:
            last = str(e) or type(e).__name__   # a dropped or cut-short answer is tried again
        time.sleep(min(60, 5 * 2 ** attempt))   # the archive has busy spells; back off
    raise RuntimeError("Gaia query failed: " + str(last))


def separation(ra1, dec1, ra2, dec2):
    """The angle between two points on the sky, in degrees. Right across RA 0
    and near the poles, where differences of coordinates are not."""
    a1, d1, a2, d2 = (math.radians(v) for v in (ra1, dec1, ra2, dec2))
    h = math.sin((d2 - d1) / 2) ** 2 + math.cos(d1) * math.cos(d2) * math.sin((a2 - a1) / 2) ** 2
    return math.degrees(2 * math.asin(min(1.0, math.sqrt(h))))


def gaia_field(wcs, mag, cell=6500):
    nx, ny = math.ceil(wcs.width / cell), math.ceil(wcs.height / cell)
    cw, ch = wcs.width / nx, wcs.height / ny
    stars = {}
    for j in range(ny):
        for i in range(nx):
            cx, cy = (i + 0.5) * cw, (j + 0.5) * ch
            ra, dec = wcs.to_sky(cx, cy)
            ra2, dec2 = wcs.to_sky(cx + cw / 2, cy + ch / 2)
            radius = separation(ra, dec, ra2, dec2) * 1.05
            rows = gaia_patch(ra, dec, radius, mag)
            for row in rows:
                stars[row["source_id"]] = row
            print(f"  patch {j * nx + i + 1}/{nx * ny}: {len(rows)} stars, {len(stars)} so far", flush=True)
    return list(stars.values())


def distance_pc(row):
    """Bailer-Jones photogeometric distance and its 16th-84th percentile range,
    else the geometric ones, else none."""
    for kind in ("photogeo", "geo"):
        try:
            med, lo, hi = (float(row.get(f"r_{k}_{kind}") or "nan") for k in ("med", "lo", "hi"))
        except ValueError:
            continue
        if med > 0:
            return med, (lo if lo > 0 else med), (hi if hi > 0 else med)
    nan = float("nan")
    return nan, nan, nan


def fetch(image, out, mag):
    wcs = Wcs(avm_tags(image))
    ra, dec = wcs.to_sky(wcs.width / 2, wcs.height / 2)
    print(f"field centre RA {ra:.4f} Dec {dec:.4f}; asking Gaia for G < {mag}", flush=True)
    rows = gaia_field(wcs, mag)
    kept = 0
    with open(out + ".tmp", "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["x", "y", "gmag", "dist_pc", "dist_lo", "dist_hi", "parallax_over_error", "source_id"])
        for row in rows:
            x, y = wcs.to_pixel(float(row["ra"]), float(row["dec"]))
            if not (0 <= x < wcs.width and 0 <= y < wcs.height):
                continue
            med, lo, hi = distance_pc(row)
            w.writerow([f"{x:.2f}", f"{y:.2f}", row["phot_g_mean_mag"], f"{med:.1f}", f"{lo:.1f}", f"{hi:.1f}",
                        row.get("parallax_over_error") or "", row["source_id"]])
            kept += 1
    if not kept:
        os.remove(out + ".tmp")
        print(f"{len(rows)} stars from Gaia and none of them inside the image, so nothing is written. "
              "Either the archive gave no answer or the image's sky coordinates are wrong.", file=sys.stderr)
        return 1
    os.replace(out + ".tmp", out)
    print(f"{len(rows)} stars from Gaia, {kept} inside the image -> {out}")


# ---------- Checking the mapping against the image ----------

def window(tiles, x, y, half=7):
    """Brightness (R+G+B) in a (2*half+1)^2 window around (x, y) from the
    full-resolution tiles, or None across a tile edge."""
    t = 512
    cx, cy = int(round(x)), int(round(y))
    tx, ty = cx // t, cy // t
    if (cx - half) // t != tx or (cx + half) // t != tx or (cy - half) // t != ty or (cy + half) // t != ty:
        return None
    path = os.path.join(tiles, f"{tx}_{ty}.jpg")
    ppm = subprocess.run(["vips", "crop", path, ".ppm", str(cx - half - tx * t), str(cy - half - ty * t),
                          str(2 * half + 1), str(2 * half + 1)], capture_output=True).stdout
    head, _, rest = ppm.partition(b"\n255\n")
    n = 2 * half + 1
    if len(rest) < n * n * 3:
        return None
    return [[rest[(j * n + i) * 3] + rest[(j * n + i) * 3 + 1] + rest[(j * n + i) * 3 + 2] for i in range(n)] for j in range(n)]


def check(stars_csv, dzi):
    with open(dzi) as f:
        size = re.search(r'Width="(\d+)"', f.read())
    width = int(size.group(1))
    top = math.ceil(math.log2(width))   # the full-resolution level (the image is wider than tall here)
    tiles = dzi[:-len(".dzi")] + "_files/%d" % top
    # Mid-bright stars: the brightest are saturated flat discs in this image,
    # the faintest drown in nebula. Which magnitudes those are, how wide a
    # window shows such a star whole and how near counts as on it can be
    # set per image (check_mags, check_half, check_within).
    lo, hi = T["check_mags"]
    half, within = T["check_half"], T["check_within"]
    rows = [r for r in csv.DictReader(open(stars_csv)) if lo <= float(r["gmag"]) <= hi]
    rows = rows[::max(1, len(rows) // 400)]

    def score(dx, dy):
        offsets, hits, tried = [], 0, 0
        for row in rows:
            win = window(tiles, float(row["x"]) + dx, float(row["y"]) + dy, half)
            if win is None:
                continue
            tried += 1
            n = len(win)
            peak = max(v for line in win for v in line)
            flat = sorted(v for line in win for v in line)
            if peak > flat[len(flat) // 2] * 1.3 + 20:
                # The peak nearest the centre: a saturated core has many equal brightest pixels.
                near = min(((i - n // 2) ** 2 + (j - n // 2) ** 2, i - n // 2, j - n // 2)
                           for j in range(n) for i in range(n) if win[j][i] >= peak * 0.95)
                offsets.append((near[1], near[2]))
                hits += abs(near[1]) <= within and abs(near[2]) <= within
        return tried, offsets, hits

    tried, offsets, hits = score(0, 0)
    ctried, coffsets, chits = score(40, -40)   # the control: positions deliberately off
    mx = sorted(o[0] for o in offsets)[len(offsets) // 2] if offsets else 0
    my = sorted(o[1] for o in offsets)[len(offsets) // 2] if offsets else 0
    print(f"{tried} stars of G {lo:g}-{hi:g} looked at, {len(offsets)} on a clear peak: {hits} of those "
          f"({100 * hits / max(1, len(offsets)):.0f}%) within {within:g} px of where Gaia puts them, median miss ({mx:+d}, {my:+d}) px. "
          f"Control, 57 px off: {chits} of {len(coffsets)} ({100 * chits / max(1, len(coffsets)):.0f}%).")


# ---------- Depth planes ----------

# Rates (Zn / Z - 1) slower than this stay with the nebula: within about 5% of
# its distance. Faster than MAX_RATE (nearer than about 330 pc for Gum 31) are
# capped there, so the handful of very near stars glide rather than streak.
MIN_RATE = 0.05
MAX_RATE = 6.0
# (name, label, lowest rate, highest rate): bands about 2.5 times apart, drawn
# in this order, so a nearer star covers a farther one where they overlap.
# Every star in a band moves at the band's median rate.
PLANES = [("behind-far", 1, -1.0, -0.25), ("behind", 2, -0.25, -MIN_RATE),
          ("front", 3, MIN_RATE, 0.15), ("front-2", 4, 0.15, 0.4), ("front-3", 5, 0.4, 1.0),
          ("near", 6, 1.0, 2.5), ("nearest", 7, 2.5, MAX_RATE)]
DUST_CELL = 64


LY_PER_PC = 3.26156


def anchor_from(text):
    """The nebula's distance in parsecs from an image's metadata text. The
    AVM standard gives avm:Distance in light-years; it is taken as parsecs
    only where the image's own note says so."""
    m = re.search(r"<avm:Distance>.*?<rdf:li>([0-9.eE+-]+)</rdf:li>", text, re.S)
    notes = re.search(r"<avm:Distance.Notes>([^<]*)</avm:Distance.Notes>", text)
    if not m:
        raise ValueError("the image has no avm:Distance; can't tell how far away the nebula is")
    value = float(m.group(1))
    if not value > 0:
        raise ValueError("the image's avm:Distance is %s; can't tell how far away the nebula is" % m.group(1))
    note = (notes.group(1) if notes else "").lower()
    in_parsecs = re.search(r"\b(pc|parsecs?)\b", note) and not re.search(r"\blight|\bly\b", note)
    return value if in_parsecs else value / LY_PER_PC


def anchor_pc(image, settings=None):
    """The nebula's distance in parsecs: the image's settings' distance_ly
    where they give one (many images carry no avm:Distance), else the
    image's own."""
    given = (settings or {}).get("distance_ly")
    if given is not None:
        return given / LY_PER_PC
    return anchor_from(image_xmp(image))


def rate(dist, anchor):
    """How fast something at `dist` slides against the nebula at `anchor`, as
    a share of the pan, when the view travels sideways: anchor / dist - 1."""
    if not dist > 0:
        return None
    return anchor / dist - 1


def confident_rate(row, anchor):
    """The rate a star can be trusted with: from the end of its distance
    range nearer the nebula, so a star moves only as fast as Gaia is sure of,
    and not at all if its range spans the nebula's distance. Capped at
    MAX_RATE; None without a distance."""
    try:
        med, lo, hi = (float(row.get(k) or "nan") for k in ("dist_pc", "dist_lo", "dist_hi"))
    except ValueError:
        return None
    if not (lo > 0 and hi > 0):
        # No published range (an older fetch): take it from the parallax's own
        # precision, a fractional error of 1 / (parallax / its error). Wider
        # than Bailer-Jones' ranges, so safer.
        try:
            poe = float(row.get("parallax_over_error") or "nan")
        except ValueError:
            poe = float("nan")
        if not poe > 1:
            return 0.0 if med > 0 else None
        lo, hi = med / (1 + 1 / poe), med / (1 - 1 / poe)
    s = rate(med, anchor)
    if s is None:
        return None
    bound = rate(hi if s > 0 else lo, anchor)
    if bound is None or bound * s <= 0:
        return 0.0
    return min(bound, MAX_RATE)


def own_rays(st):
    """A star's spikes that are its own to take, (angle, length) in full-size
    pixels. Every spike in the mosaic lies on the same six lines, so a star's
    spike can lie along another star's longer one; there the two can't be
    told apart, and taking it would cut the other. So none along a line that
    carries another star's spike through this one (st["crossed"], line
    angles mod 180), and none far longer than the star's others (more than
    three times its median), which has run along such a line."""
    rays = st.get("rays") or []
    if not rays:
        return []
    if T["footprint"] == "settled":
        return [(a, length) for a, length in rays]    # settle() has seen to them
    median = sorted(length for _, length in rays)[len(rays) // 2]
    crossed = st.get("crossed") or ()
    return [(a, length) for a, length in rays if a % 180 not in crossed and length <= 3 * median]


class SpikeLines:
    """Every long measured spike, by the line it lies on, to find which
    stars another star's spike passes through."""

    def __init__(self, stars, min_length=60, slack=4):
        self.slack, self.lines = slack, {}
        for st in stars:
            for a, length in st.get("rays") or []:
                if length >= min_length:
                    phi = a % 180
                    c, s = math.cos(math.radians(phi)), math.sin(math.radians(phi))
                    across = -st["x"] * s + st["y"] * c
                    along = st["x"] * c + st["y"] * s
                    sign = 1 if a < 180 else -1
                    self.lines.setdefault((phi, round(across / slack)), []).append((along, length, sign, id(st)))

    def crossed(self, st):
        """Line angles (mod 180) on which another star's spike reaches this star."""
        out = set()
        for phi in SPIKE_ANGLES:
            c, s = math.cos(math.radians(phi)), math.sin(math.radians(phi))
            across = -st["x"] * s + st["y"] * c
            along = st["x"] * c + st["y"] * s
            k = round(across / self.slack)
            for kk in (k - 1, k, k + 1):
                for a0, length, sign, who in self.lines.get((phi, kk), ()):
                    if who != id(st) and 0 < (along - a0) * sign <= length:
                        out.add(phi)
                        break
                if phi in out:
                    break
        return out


def through(lines, st, reach, share=0.6):
    """Whose spike (lines: a SpikeLines) passes within `reach` of this star,
    along any line, while still bright: within the first `share` of its
    length (measured to where it is all but gone). The other star's id(),
    or None."""
    span = int(math.ceil(reach / lines.slack))
    for (phi, k), spikes in lines.lines.items():
        c, s = math.cos(math.radians(phi)), math.sin(math.radians(phi))
        across = -st["x"] * s + st["y"] * c
        if abs(k - round(across / lines.slack)) > span:
            continue
        along = st["x"] * c + st["y"] * s
        for a0, length, sign, who in spikes:
            if who != id(st) and 0 < (along - a0) * sign <= share * length:
                return who
    return None


def settle(stars, near):
    """For "footprint": "settled" (broad star images with long spikes): which
    of the stars given a plane can be lifted cleanly. A star stays put,
    whatever its distance, if the image's settings list it (keep_still: one
    that was looked at and did not lift cleanly), if its halo was too large
    to measure or is larger
    than max_radius, if a spike of its runs farther than max_spike, if the
    sky around it is too uneven to put back (max_rough), if another star's
    spike runs through it, if its halo runs into that of another star with a
    halo, or if one of its spikes runs through such a star. Those that still
    move get a spike mask along every spike line, each at least spike_floor
    times the radius, and none longer than twice the star's median: one
    measured longer has run along something else. Returns how many stayed,
    by reason."""
    why = {}

    def stay(st, reason, other=None):
        st["plane"] = None
        st["why"] = reason
        st["by"] = other
        why[reason] = why.get(reason, 0) + 1

    # A halo measured beside a brighter neighbour comes out too small: the
    # neighbour's light passes for sky. The saturated core is not fooled, and
    # a halo is at least core_halo times as wide as it.
    for st in stars:
        if st["core"] > 0:
            st["radius"] = max(st["radius"], T["core_halo"] * st["core"])
    # Spikes that count: those of stars with a halo of some size. A small
    # star's "spike" is as often a larger neighbour's that it sits on.
    lines = SpikeLines([st for st in stars if st["core"] > 0 and st["radius"] >= T["spike_star"]])
    by_id = {id(st): st for st in stars}
    for st in stars:
        st["band"] = st["plane"]
        if not st["plane"]:
            continue
        longest = max((length for _, length in st["rays"]), default=0)
        if any(math.hypot(st["x"] - x, st["y"] - y) <= max(10.0, 0.5 * st["radius"]) for x, y in T["keep_still"]):
            stay(st, "listed")
        elif not st["settled"] or (T["max_radius"] and st["radius"] > T["max_radius"]):
            stay(st, "too_large")
        elif T["max_spike"] and longest > T["max_spike"]:
            stay(st, "spikes_too_long")
        elif T["max_rough"] and st["rough"] > T["max_rough"]:
            stay(st, "uneven_sky")
        elif through(lines, st, 0.8 * st["radius"]):
            stay(st, "under_a_spike", by_id[through(lines, st, 0.8 * st["radius"])])
    widest = max((st["radius"] for st in stars if st["core"] > 0), default=0)
    changed = True
    while changed:
        changed = False
        for st in stars:
            if not st["plane"]:
                continue
            reason = by = None
            reach = max((length for _, length in st["rays"]), default=0)
            for d2, other in near(st["x"], st["y"], max(st["radius"], reach) + widest):
                if other is st or other["core"] <= 0 or other["plane"] == st["plane"]:
                    continue
                # Faint stars travel with it or are cut back out; one moving
                # in step with it is no trouble; nor is the smallest kind of
                # saturated star, hardly more than a dot.
                if other["radius"] < T["spike_star"]:
                    continue
                # Halos touching at their faint edges is fine; this star's
                # reaching well into the other's is not.
                if math.sqrt(d2) < st["radius"] + 0.8 * other["radius"]:
                    reason, by = "tangled", other
                    break
                for a, length in st["rays"]:
                    if on_ray(other["x"] - st["x"], other["y"] - st["y"], a, 0.7 * length, 10, 0.6 * other["radius"]):
                        reason, by = "spike_over_a_star", other
                        break
                if reason:
                    break
            if reason:
                stay(st, reason, by)
                changed = True
    for st in stars:
        if not st["plane"]:
            continue
        measured = dict(st["rays"])
        lengths = sorted(measured.values())
        cap = 2 * lengths[len(lengths) // 2] if lengths else 0
        rays = []
        for line in SPIKE_ANGLES:
            for a in (line, line + 180):
                length = max(min(measured.get(a, 0), cap), T["spike_floor"] * st["radius"])
                if length > st["radius"]:
                    rays.append((a, length))
        st["rays"] = rays
    return why


def spike_rays(st):
    """A moving star's spike masks: (angle, length, width) in full-size
    pixels, a quarter longer than measured and a little more, and wide enough
    for the spike's soft edges; saturated stars (peaks of 150 and more above
    the sky at half size) have wider spikes."""
    width = 10 if st.get("peak", 0) >= 150 else 8
    if T["footprint"] == "settled":
        return [(a, length * 1.15 + 10, width) for a, length in own_rays(st)]
    return [(a, length * 1.25 + 10, width) for a, length in own_rays(st)]


# Label for masks that only clear the base: the sky goes back in there, but
# no band takes the light, so a crossing spike from another star there isn't
# carried off.
CLEAR_ONLY = 128
SPIKE_ANGLES = (19, 44, 76, 101, 136, 163)


def clear_rays(st):
    """Where a moving star's spikes reach in the base, cleared of them: each
    spike measured as its own, to 1.6 times its length plus 20, since
    measuring stops at the first quiet stretch, short of the faint tail.
    Only those: a direction not measured is often one where another star's
    spike crosses, and clearing it would cut that spike."""
    width = 10 if st.get("peak", 0) >= 150 else 8
    if T["footprint"] == "settled":
        return spike_rays(st)       # measured to their faint ends: nothing beyond to clear
    return [(a, 1.6 * length + 20, width) for a, length in own_rays(st)]


def on_ray(dx, dy, angle, length, width, radius):
    """Whether a star of `radius` at (dx, dy) from a moving star lies under
    the mask of its spike along `angle`."""
    c, s = math.cos(math.radians(angle)), math.sin(math.radians(angle))
    along, across = dx * c + dy * s, -dx * s + dy * c
    return 0 < along <= length + radius and abs(across) <= width / 2 + radius


SVG_BAND = 2048


def band_ranges(height, band=SVG_BAND):
    return [(y0, min(band, height - y0)) for y0 in range(0, height, band)]


def write_bands(shapes, width, height, stem, band=SVG_BAND):
    """Shapes (top, bottom, svg) as one SVG per horizontal band, <stem>-NN.svg,
    each the band's own size with only the shapes that reach into it, in
    their order. Returns how many bands."""
    ranges = band_ranges(height, band)
    for k, (y0, h) in enumerate(ranges):
        with open(f"{stem}-{k:02d}.svg.tmp", "w") as f:
            f.write(f'<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{h}" '
                    f'viewBox="0 {y0} {width} {h}" shape-rendering="crispEdges">'
                    f'<rect x="0" y="{y0}" width="{width}" height="{h}" fill="#000"/>\n')
            for top, bottom, svg in shapes:
                if bottom >= y0 and top < y0 + h:
                    f.write(svg + "\n")
            f.write("</svg>\n")
        os.replace(f"{stem}-{k:02d}.svg.tmp", f"{stem}-{k:02d}.svg")
    return len(ranges)


def band(r):
    """The plane a star moving at rate r goes in, or None to stay put."""
    if r is None or abs(r) < MIN_RATE:
        return None
    return next((name for name, label, lo, hi in PLANES if lo <= r < hi or (r == hi == MAX_RATE)), None)


def dust_map(counts, cols, rows, radius=3):
    """Light let through, 0-1, per cell, from star counts per cell: the counts
    smoothed over a square of 2 * radius + 1 cells (twice, so nearly round),
    against the density of clear sky, the 90th percentile of the cells that
    have any stars. Cells with no stars around at all (the image's empty
    border) count as clear."""
    def line(v):
        # Mean over a window, shortened at the ends; by running sums.
        sums = [0.0]
        for a in v:
            sums.append(sums[-1] + a)
        n = len(v)
        return [(sums[min(n, i + radius + 1)] - sums[max(0, i - radius)]) / (min(n, i + radius + 1) - max(0, i - radius))
                for i in range(n)]

    def box(v):
        across = []
        for y in range(rows):
            across.extend(line(v[y * cols:(y + 1) * cols]))
        out = [0.0] * (cols * rows)
        for x in range(cols):
            for y, a in enumerate(line(across[x::cols])):
                out[y * cols + x] = a
        return out
    smooth = box(box([float(c) for c in counts]))
    seen = sorted(v for v in smooth if v > 0)
    clear = seen[int(0.9 * (len(seen) - 1))] if seen else 1.0
    return [1.0 if v <= 0 else min(1.0, v / clear) for v in smooth]


def dust(detected_csv, width, height, out):
    cols, rows = math.ceil(width / DUST_CELL), math.ceil(height / DUST_CELL)
    counts = [0] * (cols * rows)
    for r in csv.DictReader(open(detected_csv)):
        if r["star"] == "1":
            x, y = int(float(r["x"]) // DUST_CELL), int(float(r["y"]) // DUST_CELL)
            if 0 <= x < cols and 0 <= y < rows:
                counts[y * cols + x] += 1
    through = dust_map(counts, cols, rows)
    with open(out + ".tmp", "wb") as f:
        f.write(f"P5\n{cols} {rows}\n255\n".encode())
        f.write(bytes(max(1, min(255, round(255 * t))) for t in through))
    os.replace(out + ".tmp", out)
    clear = sum(1 for t in through if t >= 0.9) / len(through)
    print(f"dust map {cols}x{rows}: {clear:.0%} of it clear", file=sys.stderr)


def claim(st, g, s):
    """A Gaia star of magnitude g sits on the detected star st. The brightest
    Gaia star there is the one the image shows, so it alone decides: the star
    moves at that one's confident rate s, and stays put when it has none (no
    distance, or a range spanning the nebula), however sure a fainter
    neighbour on the same peak may be."""
    if not g < st["g"]:
        return
    st["g"] = g
    st["plane"] = band(s) if s else None
    if s:
        st["rate"] = s


def write_report(stars, path):
    """Every star Gaia gave a rate, for looking over: where it is, its size,
    its rate, the band it moves in or why it stays put."""
    with open(path + ".tmp", "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["x", "y", "gmag", "rate", "radius", "longest_spike", "rough", "plane", "stays_because", "near_x", "near_y"])
        for st in stars:
            if "rate" not in st:
                continue
            by = st.get("by")
            w.writerow([st["x"], st["y"], st["g"], round(st["rate"], 4), st["radius"],
                        max((length for _, length in own_rays(st)), default=0), st["rough"], st["plane"] or "",
                        "" if st["plane"] else st.get("why") or ("slow" if band(st["rate"]) is None else "tangled"),
                        by["x"] if by else "", by["y"] if by else ""])
    os.replace(path + ".tmp", path)


def planes(image, gaia_csv, detected_csv, prefix, settings=None, report=None):
    """Which detected stars move, in which plane, and their footprints."""
    wcs = Wcs(avm_tags(image))
    anchor = anchor_pc(image, settings)
    # Detected stars, by grid, for matching and for neighbours.
    stars, cell, grid = [], 64, {}
    for r in csv.DictReader(open(detected_csv)):
        if r["star"] != "1":
            continue
        st = {"x": float(r["x"]), "y": float(r["y"]), "peak": float(r["peak"]), "radius": float(r["radius"]),
              "rays": json.loads(r["rays"]) if r["rays"] else [], "plane": None, "g": 99.0,
              # What "footprint": "settled" adds: the saturated core's radius (0 for a star without a
              # halo), whether its halo could be measured, and how uneven the sky around it is.
              "core": float(r.get("core") or 0), "settled": r.get("settled", "1") != "0", "rough": float(r.get("rough") or 0)}
        stars.append(st)
        grid.setdefault((int(st["x"] // cell), int(st["y"] // cell)), []).append(st)

    def near(x, y, reach):
        gx, gy = int(x // cell), int(y // cell)
        span = int(reach // cell) + 1
        for ox in range(-span, span + 1):
            for oy in range(-span, span + 1):
                for st in grid.get((gx + ox, gy + oy), ()):
                    d2 = (st["x"] - x) ** 2 + (st["y"] - y) ** 2
                    if d2 <= reach * reach:
                        yield d2, st

    # A Gaia star claims the detected star on its peak; where several claim
    # one, the brightest decides (claim).
    matched = unmatched = uncertain = 0
    for row in csv.DictReader(open(gaia_csv)):
        s = confident_rate(row, anchor)
        if s == 0.0:
            uncertain += 1
        try:
            x, y, g = float(row["x"]), float(row["y"]), float(row["gmag"])
        except ValueError:
            continue
        best = min(near(x, y, T["match_radius"]), default=None, key=lambda t: t[0])
        if best is None:
            unmatched += bool(s)
            continue
        claim(best[1], g, s)
        matched += bool(s)

    # A star tangled with a comparably bright neighbour, their halos
    # overlapping, stays: lifting one out leaves half of the other behind.
    tangled, kept_still = 0, {}
    if T["footprint"] == "settled":
        for st in stars:
            st["rays"] = [tuple(ray) for ray in st["rays"]]
        kept_still = settle(stars, near)
        tangled = kept_still.get("tangled", 0)
    for st in stars:
        if not st["plane"] or T["footprint"] == "settled":
            continue
        for d2, other in near(st["x"], st["y"], st["radius"] + 40):
            if other is st or other["plane"] == st["plane"] or other["peak"] < 0.5 * st["peak"]:
                continue
            if math.sqrt(d2) < 0.8 * (st["radius"] + other["radius"]):
                tangled += 1
                st["plane"] = None
                break
    movers = [st for st in stars if st["plane"]]
    lines = SpikeLines(stars)
    crossed = 0
    for st in movers:
        st["crossed"] = lines.crossed(st)
        crossed += len(st["crossed"]) > 0
    # The masks are drawn as SVG, in horizontal bands, each file holding only
    # the shapes that reach into it: the renderer walks every shape in a file
    # for each strip it draws, so one file of the whole image takes the better
    # part of an hour. Each star's spikes are one path. Shapes are kept in
    # drawing order with how far up and down they reach.
    shapes = []

    def rays_shape(x, y, rays, colour):
        d = " ".join(f"M{x:.1f},{y:.1f}L{x + length * math.cos(math.radians(a)):.1f},"
                     f"{y + length * math.sin(math.radians(a)):.1f}" for a, length, _ in rays)
        ys = [y] + [y + length * math.sin(math.radians(a)) for a, length, _ in rays]
        w = rays[0][2]
        shapes.append((min(ys) - w, max(ys) + w,
                       f'<path d="{d}" stroke="{colour}" stroke-width="{w}" fill="none"/>'))

    def circle_shape(x, y, r, colour):
        shapes.append((y - r - 1, y + r + 1, f'<circle cx="{x:.1f}" cy="{y:.1f}" r="{r:.1f}" fill="{colour}"/>'))

    settled = T["footprint"] == "settled"
    # For "settled", every mask is drawn `soften` pixels larger all round,
    # and make-layers fades it out over that margin: a mask's edge then
    # shows neither in the sky a star leaves nor around the star as it goes.
    soften = T["soften"] if settled else 0

    def taper_shape(st, rays, colour):
        """Spikes as wedges: as wide as a third of the halo at the star,
        narrowing to the stroke width at the spike's end, and from there to
        a point a third of its length further on, over which the mask thins
        out: a spike has no end, only a tail too faint to follow. A bright
        star's spikes are broad where they leave its halo."""
        x, y = st["x"], st["y"]
        d, ys = [], [y]
        for a, length, width in rays:
            c, sn = math.cos(math.radians(a)), math.sin(math.radians(a))
            h0, h1 = max(width, 0.3 * st["radius"]) / 2 + soften, width / 2 + soften / 2
            tx, ty = x + length * c, y + length * sn
            tail = length * T["spike_tail"]
            px, py = x + tail * c, y + tail * sn
            d.append(f"M{x - h0 * sn:.1f},{y + h0 * c:.1f}L{tx - h1 * sn:.1f},{ty + h1 * c:.1f}L{px:.1f},{py:.1f}"
                     f"L{tx + h1 * sn:.1f},{ty - h1 * c:.1f}L{x + h0 * sn:.1f},{y - h0 * c:.1f}Z")
            ys.append(py)
        reach = max(rays[0][2], 0.3 * st["radius"]) + soften
        shapes.append((min(ys) - reach, max(ys) + reach, f'<path d="{" ".join(d)}" fill="{colour}"/>'))

    if settled:
        # Under everything: every star that stays, in the green channel,
        # with the spikes of those large enough to have any.
        # make-layers' smooth fill leaves them out of the sky it carries
        # into a hole.
        for st in stars:
            if not st["plane"]:
                circle_shape(st["x"], st["y"], st["radius"], "#00ff00")
                if st["core"] > 0 and st["radius"] >= T["spike_star"] and st["rays"]:
                    rays_shape(st["x"], st["y"], [(a, length, 12) for a, length in st["rays"]], "#00ff00")
    # For "settled": the fainter stars around a moving star. One inside its
    # halo, or on one of its spikes, rides along, whole: the star's light
    # there is too bright or too narrow to tell from the neighbour's, and cut
    # out it would keep a piece of halo or spike where the star had been.
    # One at the halo's faint edge, or just touching a spike or on its tail,
    # is cut out and stays. (Stars with halos of their own are no
    # neighbours of a moving star: settle() left such a star where it was.)
    # The cuts are drawn apart from the masks, in <prefix>-cuts-NN.svg:
    # make-layers takes from under a cut only what the moving star's halo is
    # around it.
    cuts, riding, cut = [], set(), {}
    for st in movers:
        if not settled:
            break
        wedges = spike_rays(st)
        radius = st["radius"]
        reach = max([radius] + [length * T["spike_tail"] for _, length, _ in wedges]) + 60
        st["riders"] = []
        for d2, other in near(st["x"], st["y"], reach):
            if other is st or other["plane"]:
                continue
            d = math.sqrt(d2)
            dx, dy = other["x"] - st["x"], other["y"] - st["y"]
            small = other["radius"] < T["spike_star"]
            if d <= radius or (small and any(on_ray(dx, dy, a, length, width + 2 * soften, 0) for a, length, width in wedges)):
                st["riders"].append(other)
                riding.add(id(other))
            elif d < radius + soften + other["radius"] or any(
                    on_ray(dx, dy, a, length * T["spike_tail"], width + 2 * soften, other["radius"]) for a, length, width in wedges):
                cut[id(other)] = other
    for other in cut.values():
        if id(other) not in riding:
            size = max(3.0, other["radius"])
            cuts.append((other["y"] - size - 1, other["y"] + size + 1,
                         f'<circle cx="{other["x"]:.1f}" cy="{other["y"]:.1f}" r="{size:.1f}" fill="#fff"/>'))
    # Under everything: the base cleared along each moving star's spikes.
    for st in movers:
        rays = clear_rays(st)
        if rays and not settled:
            rays_shape(st["x"], st["y"], rays, f"#{CLEAR_ONLY:02x}0000")
    for name, label, *_ in PLANES:
        colour = f"#{label:02x}0000"
        for st in (m for m in movers if m["plane"] == name):
            circle_shape(st["x"], st["y"], st["radius"] + soften, colour)
            # The spikes go with their star, all of each one measured.
            rays = spike_rays(st)
            if rays and settled:
                taper_shape(st, rays, colour)
            elif rays:
                rays_shape(st["x"], st["y"], rays, colour)
            for other in st.get("riders", ()):
                circle_shape(other["x"], other["y"], other["radius"] + soften, colour)
    # Neighbours that stay put are cut back out of a moving star's halo, so
    # a cluster doesn't travel with its brightest member, and out of its
    # spikes' masks.
    carved = 0
    for st in movers:
        if settled:
            break
        for d2, other in near(st["x"], st["y"], st["radius"] + 40):
            if other is st or other["plane"]:
                continue
            d = math.sqrt(d2)
            if d > 0.4 * st["radius"] + 2:
                circle_shape(other["x"], other["y"], max(3.0, min(other["radius"], d - 0.3 * st["radius"])), "#000")
                carved += 1
        for a, length, width in clear_rays(st) or spike_rays(st):
            c, sn = math.cos(math.radians(a)), math.sin(math.radians(a))
            t = st["radius"] + 40
            while t < length + 32:
                for d2, other in near(st["x"] + t * c, st["y"] + t * sn, 48):
                    if other is st or other["plane"] or other.get("kept"):
                        continue
                    if on_ray(other["x"] - st["x"], other["y"] - st["y"], a, length, width, other["radius"]):
                        other["kept"] = True
                        circle_shape(other["x"], other["y"], max(3.0, other["radius"]), "#000")
                        carved += 1
                t += 64
    carved += len(cuts)
    if settled:
        write_bands(cuts, wcs.width, wcs.height, prefix + "-cuts")
    bands = write_bands(shapes, wcs.width, wcs.height, prefix + "-planes")
    info = {"anchor_pc": round(anchor, 1), "min_rate": MIN_RATE, "max_rate": MAX_RATE, "detected": len(stars), "gaia_matched": matched,
            "gaia_unseen": unmatched, "gaia_uncertain": uncertain, "neighbours_kept_still": carved, "tangled_kept_still": tangled, "spikes_on_others_lines": crossed,
            "svg_bands": bands, "planes": []}
    if kept_still:
        info["kept_still"] = dict(sorted(kept_still.items()))
    if settled:
        info["riding_along"] = len(riding)
    for name, label, lo, hi in PLANES:
        rs = sorted(m["rate"] for m in movers if m["plane"] == name)
        info["planes"].append({"name": name, "label": label, "stars": len(rs),
                               "rate": round(rs[len(rs) // 2], 4) if rs else 0})
    with open(prefix + "-depth.json.tmp", "w") as f:
        json.dump(info, f, indent=2)
        f.write("\n")
    os.replace(prefix + "-depth.json.tmp", prefix + "-depth.json")
    if report:
        write_report(stars, report)
    print(json.dumps(info))


def configure(settings):
    """Take an image's particulars from its settings (image_settings.py):
    the lines its spikes lie on. Whatever it leaves out stays as built in."""
    global SPIKE_ANGLES, T
    if settings.get("spike_angles"):
        SPIKE_ANGLES = tuple(settings["spike_angles"])
    T = image_settings.tuning(settings)


def settings_from(argv, guess):
    """The image's settings: the file or name after --settings (taken out of
    argv), else images/<name>.json for the name `guess`, the one its files
    go by; {} where there is none."""
    if "--settings" in argv:
        i = argv.index("--settings")
        if i + 1 >= len(argv):
            raise ValueError("--settings needs a name or a file")
        chosen = argv[i + 1]
        del argv[i:i + 2]
        return image_settings.load(chosen)
    return image_settings.load(guess)


def main(argv):
    argv = list(argv)
    # The image's name, as its files carry it: <name>-gaia.csv, or the prefix
    # planes writes to.
    guess = None
    if len(argv) >= 4 and argv[1] == "fetch":
        guess = image_settings.name_from(argv[3], "-gaia.csv")
    elif len(argv) >= 4 and argv[1] == "check":
        guess = image_settings.name_from(argv[2], "-gaia.csv")
    elif len(argv) >= 6 and argv[1] == "planes":
        guess = image_settings.name_from(argv[5], "")
    try:
        settings = settings_from(argv, guess)
    except (OSError, ValueError) as e:
        print(e, file=sys.stderr)
        return 2
    configure(settings)
    report = None
    if "--report" in argv:
        i = argv.index("--report")
        if i + 1 >= len(argv):
            print("--report needs a file", file=sys.stderr)
            return 2
        report = argv[i + 1]
        del argv[i:i + 2]
    if len(argv) >= 4 and argv[1] == "fetch":
        mag = float(argv[argv.index("--mag") + 1]) if "--mag" in argv else 19
        return fetch(argv[2], argv[3], mag) or 0
    elif len(argv) == 4 and argv[1] == "check":
        check(argv[2], argv[3])
    elif len(argv) == 6 and argv[1] == "planes":
        planes(argv[2], argv[3], argv[4], argv[5], settings, report)
    elif len(argv) == 6 and argv[1] == "dust":
        dust(argv[2], int(argv[3]), int(argv[4]), argv[5])
    else:
        print(__doc__, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
