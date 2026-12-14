# Building the tiles yourself

You only need this to rebuild the Gum 31 tiles from the original image, or to drift
across a different image. To just use Omadrift, see the [README](README.md).

## What you need

- `vips` (package `libvips`) and `python3`. On Omarchy: `omarchy pkg add libvips`.
- The image. Gum 31 is the "Full Res For Print" TIFF of STScI release 2026-211a
  (45,680 × 28,406, 2.2 GB).
- Disk: about 60 GB of scratch space while the depth layers are made (removed at the
  end), and 1.3 GB for the finished tiles.
- Only if you change the shaders: Qt's shader compiler, `qsb` (package
  `qt6-shadertools`).

## The plain tiles

```bash
tools/make-tiles ~/Pictures/image.tif gum31
```

This cuts the image into a Deep Zoom pyramid in `~/.local/share/omadrift`: `gum31.dzi`,
`gum31_files/` and `gum31.drift.json`. That last file holds the part of the image free of
empty borders, which the view stays inside, and the title and credit line read from the
image's own metadata. An earlier pyramid of the same name is
replaced only once the new one is complete. It takes a few minutes.

The drift works with only this: one flat layer, no depth.

## The depth layers

```bash
tools/star_depths.py fetch ~/Pictures/image.tif ~/.local/share/omadrift/gum31-gaia.csv
tools/star_depths.py check ~/.local/share/omadrift/gum31-gaia.csv ~/.local/share/omadrift/gum31.dzi
tools/make-layers ~/Pictures/image.tif gum31
```

- `fetch` asks ESA's Gaia archive for the stars in the image's field, with their
  distances. **This is the one step that uses the network.** It sends the sky
  coordinates of the field, read from the image's metadata, and a brightness limit to
  `gea.esac.esa.int`, and nothing else. It needs an image that says where it sits on the
  sky and how far away its subject is (AVM tags, as outreach images from STScI, ESA and
  ESO carry).
- `check` looks at a sample of the brighter stars in the tiles and reports how many sit
  within 2 pixels of where Gaia says they are, beside a control with the positions
  deliberately moved off. Run it before trusting the result: a good match scores high
  and the control low.
- `make-layers` finds the image's stars by their shape, lifts out the ones Gaia gives a
  sure enough distance, fills the sky behind them, and writes a base pyramid and one
  pyramid per band of speeds. It needs an 8-bit RGB image. Its header says how each step
  works.

Without the Gaia file, `make-layers` puts every star in one layer that floats in front.
That looks like depth but is not measured, so say so if you share it.

What the tools need to know about an image that is not in its pixels is in
`images/<name>.json`: its title and credit, where it is published, the subject's distance
in light-years (many images carry none), the lines its diffraction spikes lie on, and,
under `detect`, any tuning for finding and lifting its stars. Every value left out keeps
the built-in one, and the built-in ones are those Gum 31 was made with.
`tools/image_settings.py` lists each value and what it does.

Cosmic Cliffs is made the same way from ESA/Webb's `weic2205a.tif`, under the name
`cosmic-cliffs`. Its settings ask for two things Gum 31 does not use. Webb's stars are
broad and structured, so each one's footprint is measured on the picture itself
(`"footprint": "settled"`), and a star is lifted only where that can be done cleanly.
And what a star leaves behind is filled by carrying its surroundings smoothly across the
hole (`"fill": "smooth"`), since copied sky texture shows over bright cloud. Its `check`
looks at fainter stars (G 16 to 19), because the brighter ones are saturated discs. A
full run takes about five minutes.

## Another image

Give it another name and point the settings at it:

```bash
tools/make-tiles ~/Pictures/other.tif other
```

and in `~/.config/omadrift/config.json`:

```json
{ "source": "~/.local/share/omadrift/other.dzi" }
```

It should be much larger than the screen, or there is nowhere to drift.

## Tests

```bash
node tools/test_drift.cjs
python3 -m unittest discover -s tools -p 'test_*.py'
```

## The shaders

The compiled shaders (`*.qsb`) are committed so that nothing is built on install. After
changing a `.frag` or `.vert`:

```bash
for s in drift prep occupancy guide; do /usr/lib/qt6/bin/qsb --qt6 -o $s.frag.qsb $s.frag; done
/usr/lib/qt6/bin/qsb --qt6 -b -o drift.vert.qsb drift.vert
```

## Making a release

```bash
tools/pack-tiles gum31
```

writes `omadrift-gum31-standard.tar` and `omadrift-gum31-full.tar` to `~/omadrift-release`
and their checksums to `tiles/gum31.sha256`. Commit the checksums, then upload the two
archives to the release named in `setup` (`tiles-gum31-1`). `setup` unpacks a download
only if it matches the committed checksum.

An image small enough to fetch in one go is packed whole:

```bash
tools/pack-tiles --whole cosmic-cliffs
```

writes `omadrift-cosmic-cliffs.tar` (59 MB) for the release `tiles-cosmic-cliffs-1`.
`images/index.json` is the list `setup` and the picker read: for each drifting image its
release, its archives and the room it needs. `tools/make-thumb <name>` makes the picture
the picker shows for it.

```bash
tools/make-photos
```

fetches the pictures listed in `photos/sources.json` from their publishers (about 950 MB in
all), shrinks each to 3840 pixels wide with a smaller copy for the picker, and writes
`omadrift-photos-2.tar` (97 MB) with its checksum in `tiles/photos.sha256`, and
`photos/CREDITS.md`, a copy of which goes in the archive beside the pictures. The archive
goes in its own release, `photos-2`. `tools/make-photos --credits` writes
`photos/CREDITS.md` again from `photos/sources.json` and nothing else.

## What it costs

`tools/bench.py` measures GPU load, power draw and shell CPU for a setting, and puts your
settings back afterwards. It reads AMD GPUs only. See its header.
