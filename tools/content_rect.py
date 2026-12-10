#!/usr/bin/env python3
"""Find the part of a Deep Zoom image the drift may show: the largest rectangle
with no empty (black) border in it, so the screen never slides onto the jagged
black edges that mosaics like JWST's have. Writes <name>.drift.json beside the
.dzi, in full-resolution pixels. Given the source image too, it also records
the title and credit line that image carries in its metadata, which the
drift's menu shows.

    content_rect.py ~/.local/share/omadrift/gum31.dzi [source.tif]

Works on a 1/32 scale copy assembled from the pyramid's own tiles, then trims
one cell from each side for the soft edge between content and border.
"""
import base64
import html
import json
import math
import os
import re
import subprocess
import sys
import tempfile

SHRINK_LEVELS = 5   # 1/32 scale
THRESHOLD = 10      # a cell whose brightest channel is below this is empty


def parse_dzi(text):
    def attr(name):
        m = re.search(r'\b%s\s*=\s*"([^"]*)"' % name, text)
        return m.group(1) if m else None
    info = {k: int(attr(k.capitalize()) or 0) for k in ("width", "height")}
    info["tile"] = int(attr("TileSize") or 0)
    info["format"] = attr("Format") or ""
    if not (info["width"] > 0 and info["height"] > 0 and info["tile"] > 0) or int(attr("Overlap") or 0):
        raise ValueError("not a Deep Zoom image without tile overlap")
    if not re.fullmatch(r"[A-Za-z0-9]+", info["format"]):
        raise ValueError("odd tile format")
    return info


def largest_rectangle(mask, width, height):
    """The largest-area all-true rectangle in a row-major mask, as (x, y, w, h)."""
    heights = [0] * width
    best, best_area = (0, 0, 0, 0), 0
    for y in range(height):
        row = mask[y * width:(y + 1) * width]
        for x in range(width):
            heights[x] = heights[x] + 1 if row[x] else 0
        stack = []
        for x in range(width + 1):
            h = heights[x] if x < width else 0
            while stack and heights[stack[-1]] > h:
                top = stack.pop()
                left = stack[-1] + 1 if stack else 0
                area = heights[top] * (x - left)
                if area > best_area:
                    best_area = area
                    best = (left, y - heights[top] + 1, x - left, heights[top])
            stack.append(x)
    return best


def read_ppm(path):
    data = open(path, "rb").read()
    fields, pos = [], 0
    while len(fields) < 4:
        while data[pos:pos + 1].isspace():
            pos += 1
        if data[pos:pos + 1] == b"#":
            pos = data.index(b"\n", pos) + 1
            continue
        end = pos
        while not data[end:end + 1].isspace():
            end += 1
        fields.append(data[pos:end])
        pos = end
    if fields[0] != b"P6" or fields[3] != b"255":
        raise ValueError("expected an 8-bit P6 PPM")
    w, h = int(fields[1]), int(fields[2])
    return w, h, data[pos + 1:pos + 1 + w * h * 3]


def content_mask(pixels, width, height, threshold=THRESHOLD):
    return [max(pixels[i], pixels[i + 1], pixels[i + 2]) >= threshold for i in range(0, width * height * 3, 3)]


def overview(dzi_path, info, workdir):
    top = math.ceil(math.log2(max(info["width"], info["height"])))
    level = max(0, top - SHRINK_LEVELS)
    scale = 2 ** (top - level)
    w, h = math.ceil(info["width"] / scale), math.ceil(info["height"] / scale)
    cols, rows = math.ceil(w / info["tile"]), math.ceil(h / info["tile"])
    tiles = dzi_path[:-len(".dzi")] + "_files/%d" % level
    names = " ".join("%s/%d_%d.%s" % (tiles, c, r, info["format"]) for r in range(rows) for c in range(cols))
    joined, ppm = os.path.join(workdir, "joined.v"), os.path.join(workdir, "overview.ppm")
    quiet = {"stderr": subprocess.DEVNULL, "check": True}
    subprocess.run(["vips", "arrayjoin", names, joined, "--across", str(cols)], **quiet)
    subprocess.run(["vips", "crop", joined, ppm, "0", "0", str(w), str(h)], **quiet)
    return scale, read_ppm(ppm)


def content_rect(dzi_path):
    info = parse_dzi(open(dzi_path).read())
    with tempfile.TemporaryDirectory() as work:
        scale, (w, h, pixels) = overview(dzi_path, info, work)
    x, y, rw, rh = largest_rectangle(content_mask(pixels, w, h), w, h)
    # One cell in from each side, and never past the image.
    x0, y0 = (x + 1) * scale, (y + 1) * scale
    x1 = min(info["width"], (x + rw - 1) * scale)
    y1 = min(info["height"], (y + rh - 1) * scale)
    if x1 <= x0 or y1 <= y0:
        return info, {"x": 0, "y": 0, "width": info["width"], "height": info["height"]}
    return info, {"x": x0, "y": y0, "width": x1 - x0, "height": y1 - y0}


def credit_from_xmp(text):
    """The title and credit line in an image's XMP metadata, as astronomy
    outreach images carry them: {"title": ..., "credit": ...}, either missing
    if the image doesn't say."""
    found = {}
    for key, tag in (("title", "dc:title"), ("credit", "photoshop:Credit")):
        m = (re.search(r"<%s[^>]*>(.*?)</%s>" % (tag, tag), text, re.S)
             or re.search(r'%s="([^"]*)"' % tag, text))
        if not m:
            continue
        value = html.unescape(" ".join(re.sub(r"<[^>]+>", " ", m.group(1)).split()))
        if value:
            found[key] = value[:400]
    return found


def image_xmp(image):
    """The image's XMP packet as text: "" when the image has none, None when
    no tool here can read the image. vips reads it from any format it opens;
    tiffinfo is the fallback for a TIFF."""
    opened = False
    try:
        done = subprocess.run(["vipsheader", "-f", "xmp-data", image], capture_output=True)
        if done.returncode == 0:
            text = base64.b64decode(done.stdout, validate=False).decode("utf-8", "replace")
            if "<" in text:
                return text
        opened = subprocess.run(["vipsheader", "-f", "width", image], capture_output=True).returncode == 0
    except (OSError, ValueError):
        pass
    try:
        done = subprocess.run(["tiffinfo", image], capture_output=True, text=True, errors="replace")
        if done.returncode == 0 and done.stdout:
            return done.stdout
    except OSError:
        pass
    return "" if opened else None


def image_credit(image):
    """credit_from_xmp for an image on disk; None if its metadata can't be read."""
    text = image_xmp(image)
    return None if text is None else credit_from_xmp(text)


def main(argv):
    if len(argv) not in (2, 3) or not argv[1].endswith(".dzi"):
        print("usage: content_rect.py <image.dzi> [source image]", file=sys.stderr)
        return 2
    dzi = os.path.abspath(argv[1])
    info, rect = content_rect(dzi)
    sidecar = {"content": rect}
    credit = image_credit(argv[2]) if len(argv) == 3 else {}
    sidecar.update(credit or {})
    out = dzi[:-len(".dzi")] + ".drift.json"
    with open(out + ".tmp", "w") as f:
        json.dump(sidecar, f, indent=2, ensure_ascii=False)
        f.write("\n")
    os.replace(out + ".tmp", out)
    kept = rect["width"] * rect["height"] / (info["width"] * info["height"])
    print("%s: drifts within %dx%d at (%d, %d), %.0f%% of the image"
          % (out, rect["width"], rect["height"], rect["x"], rect["y"], kept * 100))
    if "credit" in sidecar:
        print("credit: %s" % sidecar["credit"])
    elif credit is None:
        print("could not read the image's metadata (needs vips or tiffinfo); "
              "add \"credit\" to %s by hand" % out)
    elif len(argv) == 3:
        print("the image names no credit; add \"credit\" to %s by hand if it has one" % out)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
