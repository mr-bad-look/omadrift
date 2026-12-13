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
