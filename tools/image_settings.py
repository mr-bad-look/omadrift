#!/usr/bin/env python3
"""What the tools need to know about one image that is not in its pixels:
images/<name>.json in the repository.

    image_settings.py path <name>                    the file for a name, if there is one
    image_settings.py get <name-or-file> <key> [default]

Keys:

    title, credit    for the menu, where the image's own metadata lacks them
    page, url        where the image is published, and the file itself
    distance_ly      the subject's distance in light-years; used in place of
                     the image's avm:Distance, which many images lack
    spike_angles     the lines its diffraction spikes lie on: image axes, y
                     down, degrees, mod 180 (measured from bright isolated stars)
    detect           tuning for finding and lifting its stars, by name; every
                     value left out keeps the tools' built-in one

The built-in values are the ones Gum 31 was made with, so an image without a
file, or with an empty one, is treated exactly as Gum 31 is. `get` prints a
value for make-layers (a dotted key reaches into `detect`; a list is printed
with spaces between its items; the default, or nothing, where the key is
absent).
"""
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
FOLDER = os.path.join(os.path.dirname(HERE), "images")
KEYS = ("title", "credit", "page", "url", "distance_ly", "spike_angles", "detect")

# Every tuning value an image may set under "detect", with the built-in value:
# the one Gum 31 was made with. None means the step is left out.
DETECT = {
    # The sky behind the stars is the 35th percentile over a window this many
    # pixels wide, of the image shrunk by this much: 17 at quarter size, 68 px,
    # comfortably wider than a star.
    "sky_shrink": 4,
    "sky_window": 17,
    # What a lifted star leaves behind. "texture": the sky estimate with
    # the sky's texture from about 450 px away. "smooth": for broad star
    # images over bright nebula, the sky around the hole carried across it,
    # with fine grain from the four `grain_shifts` away (x y, four times;
    # between the spike lines): see make-layers.
    "fill": "texture",
    "grain_shifts": [225, 390, -225, -390, -225, 390, 225, -390],
    # detect_stars.py works on the light above the sky shrunk by this much,
    # so that a star is a few pixels across whatever the telescope's.
    "detect_scale": 2,
    # A saturated star's flat top: how wide it may be (detection pixels), how
    # lopsided its surroundings, and how far it must fall four pixels beyond.
    "flat_core_max": 18,
    "flat_asym_max": 0.35,
    "flat_fall": 0.65,
    # How a star's footprint is measured. "median": by the median profile of
    # the light above the sky, out to 40 detection pixels, with spikes where
    # the line stays bright. "settled": for broad, structured star images
    # (Webb's), from the picture itself: see detect_stars.py.
    "footprint": "median",
    # For "settled", all in full-size pixels and grey levels. A halo's size
    # is how far out it stands `halo_level` above the sky around it, times
    # `halo_factor`: every star has the same image, so the faint outer halo
    # scales with the bright inner one, which a nebula behind can't hide.
    # Followed as far as `halo_reach`; a star larger than that stays put.
    "halo_level": 30,
    "halo_factor": 2.2,
    "halo_reach": 600,
    # Spikes: measured for stars this bright above the sky and for every star
    # known to be there, as far as this, until the line stands less than
    # `spike_edge` above the sky on both sides of it.
    "spikes_from": 60,
    "spike_reach": 3200,
    "spike_edge": 1.2,
    # For "settled": a peak this bright above the sky with a saturated top
    # is a star whatever its shape.
    "sure_peak": 80,
    # How far (full-size pixels) a Gaia star may sit from the star it is.
    "match_radius": 3.0,
    # For "settled": a star stays put if its halo is wider than this, a
    # spike of its longer than this, or the sky around it more uneven than
    # this (see detect_stars.py Halo.rough); None for no limit. And every
    # spike line of a star that moves gets a mask at least this many times
    # its radius long, measured or not.
    "max_radius": None,
    "max_spike": None,
    "max_rough": None,
    "spike_floor": 0,
    # For "settled": a star counts as one with a halo and spikes of its own,
    # which a moving star can be tangled with or cross, if its halo is at
    # least this wide (full-size pixels). Smaller ones travel with a moving
    # star whose halo they sit in, or are cut back out at its edge.
    "spike_star": 25,
    # For "settled": a halo is taken to be at least this many times as wide
    # as the star's saturated core, whatever was measured.
    "core_halo": 6,
    # For "settled": stars to leave where they are whatever their distance,
    # as [x, y] in full-size pixels: ones that were looked at and did not
    # lift cleanly.
    "keep_still": [],
    # star_depths.py check: the Gaia magnitudes of the stars it looks for
    # (bright enough to stand clear, not so bright as to be flat discs wider
    # than the window), half the width of the window it looks in, and how
    # many pixels from the star's place still counts as on it.
    "check_mags": [12, 16],
    "check_half": 7,
    "check_within": 2,
    # For "settled": masks are drawn this many pixels larger all round and
    # fade out over that margin; a spike's mask runs on to a point at this
    # many times the spike's length, thinning out.
    "soften": 8,
    "spike_tail": 1.35,
}


def path_for(name):
    """images/<name>.json for an image's name, or None if it has no file. A
    name is letters, digits, dot, dash or underscore, as make-tiles takes."""
    if not name or not re.fullmatch(r"[A-Za-z0-9._-]+", name) or name.startswith("."):
        return None
    path = os.path.join(FOLDER, name + ".json")
    return path if os.path.isfile(path) else None


def name_from(path, suffix):
    """The image's name from one of its conventional file names: the name in
    <name>-gaia.csv (suffix "-gaia.csv"), or the whole base name with ""."""
    base = os.path.basename(path)
    if suffix:
        return base[:-len(suffix)] if base.endswith(suffix) and len(base) > len(suffix) else None
    return base or None


def check(settings, where="settings"):
    """The settings if they are sound, else a ValueError saying what is not."""
    if not isinstance(settings, dict):
        raise ValueError(f"{where}: not a JSON object")
    unknown = sorted(set(settings) - set(KEYS))
    if unknown:
        raise ValueError(f"{where}: unknown key {', '.join(unknown)} (known: {', '.join(KEYS)})")
    for key in ("title", "credit", "page", "url"):
        if key in settings and not isinstance(settings[key], str):
            raise ValueError(f"{where}: {key} must be text")
    if "distance_ly" in settings:
        d = settings["distance_ly"]
        if isinstance(d, bool) or not isinstance(d, (int, float)) or not d > 0:
            raise ValueError(f"{where}: distance_ly must be a number of light-years above 0")
    if "spike_angles" in settings:
        angles = settings["spike_angles"]
        if (not isinstance(angles, list) or not angles
                or any(isinstance(a, bool) or not isinstance(a, (int, float)) or not 0 <= a < 180 for a in angles)):
            raise ValueError(f"{where}: spike_angles must be a list of line angles, each from 0 up to 180")
    if "detect" in settings:
        if not isinstance(settings["detect"], dict):
            raise ValueError(f"{where}: detect must be an object of tuning values")
        unknown = sorted(set(settings["detect"]) - set(DETECT))
        if unknown:
            raise ValueError(f"{where}: unknown detect value {', '.join(unknown)}")

        def number(v):
            return isinstance(v, (int, float)) and not isinstance(v, bool)

        def pair(v):
            return isinstance(v, list) and len(v) == 2 and all(number(a) for a in v)

        still = settings["detect"].get("keep_still", [])
        if not isinstance(still, list) or not all(pair(p) for p in still):
            raise ValueError(f"{where}: detect.keep_still must be a list of [x, y] places")
        if not pair(settings["detect"].get("check_mags", [0, 0])):
            raise ValueError(f"{where}: detect.check_mags must be two magnitudes, brightest first")
    return settings


def load(name_or_path):
    """The settings for an image, by name or by file; {} for a name without a
    file, or for None. A file that is named but missing or unsound is an error."""
    if not name_or_path:
        return {}
    path = name_or_path
    if not (os.sep in name_or_path or name_or_path.endswith(".json")):
        path = path_for(name_or_path)
        if path is None:
            return {}
    with open(path) as f:
        return check(json.load(f), path)


def tuning(settings):
    """Every tuning value: the built-in ones with the image's own over them."""
    return {**DETECT, **((settings or {}).get("detect") or {})}


def lookup(settings, key, default=None):
    """A value by dotted key ("spike_angles", "detect.sky_window"). A tuning
    value the image doesn't set is the built-in one."""
    if key.startswith("detect."):
        return tuning(settings).get(key[len("detect."):], default)
    return settings.get(key, default) if isinstance(settings, dict) else default


def shown(value):
    if isinstance(value, bool):
        return "1" if value else "0"
    if isinstance(value, list):
        return " ".join(shown(v) for v in value)
    if isinstance(value, float) and value == int(value):
        return str(int(value))
    return str(value)


def main(argv):
    if len(argv) == 3 and argv[1] == "path":
        path = path_for(argv[2])
        if path:
            print(path)
        return 0
    if len(argv) in (4, 5) and argv[1] == "get":
        try:
            value = lookup(load(argv[2]), argv[3])
        except (OSError, ValueError) as e:
            print(e, file=sys.stderr)
            return 1
        if value is None and len(argv) == 5:
            value = argv[4]
        if value is not None:
            print(shown(value))
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
