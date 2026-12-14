# Omadrift

A desktop background for [Omarchy](https://omarchy.org) that glides very slowly across
the Nancy Grace Roman Space Telescope's 1.3-gigapixel image of the nebula Gum 31, with the
foreground and background stars sliding past the nebula at rates set by their catalogued
distances. A second image drifts the same way: the James Webb Space Telescope's "Cosmic
Cliffs", the edge of the same cloud. It is a wallpaper, and every figure in it is an
approximation.

![A stretch of the Gum 31 nebula as Omadrift shows it](preview.png)

The picker: every picture as a card, each screen's preview, and the settings under them.

![The picker open over the drift: a row of picture cards with Gum 31 chosen, a preview of each screen, and the settings for speed, depth, zoom, blacks and quality](docs/screenshots/picker.jpg)

Two screens of different sizes showing one picture between them (Webb's Cosmic Cliffs).

![Two screens side by side, one smaller than the other, with a single image of the Cosmic Cliffs running across both](docs/screenshots/span.jpg)

It is a plugin for the Omarchy shell (Quickshell on Hyprland). It is a personal project,
shared as it is: no warranty and no promise of support. If it breaks something, that is
yours to sort out (see the [licence](LICENSE)).

## What it does

- Pans across the 45,680 × 28,406 image at a couple of pixels a second, keeping clear of
  its empty borders. One crossing takes about two and a half hours and the path never
  repeats.
- Loads only the tiles under the screen, so the 3.9 GB image is never decoded whole.
- With depth on, 9,598 stars move against the nebula in seven layers, each at the rate
  perspective gives for its distance from us.
- Drifts across Webb's Cosmic Cliffs too (14,575 × 8,441, a 59 MB download), where 77
  stars move in seven layers. Fetch it with `setup cosmic-cliffs` and choose it in the
  picker.
- Stops when a window covers the desktop, and then costs nothing.
- Has a picker, laid out like Omarchy's own for themes and backgrounds: a row of
  pictures to page through, a ribbon above it to choose their category (Drift, Space,
  Spaceflight, Aerospace, or All), every connected screen in miniature showing what it
  would look like, and the settings (speed, depth, zoom, black level, quality) underneath.
  A picture you page to is a preview until you press Apply (or Enter); the settings take
  effect at once. Right-click the bar button to open it, or bind a key to
  `omarchy-shell omadrift.menu toggle`.
- Each screen can show something different: a drifting image, a still, a soft glow of
  the drift image's colours, or your usual wallpaper. Pick a screen in the picker to set
  it on its own; with none picked, a choice goes to all of them.
- With more than one screen, "Span screens" shows one picture across them, a still or a
  drifting image, each screen showing its part of it. A drifting image moves as one
  picture: one camera for all of them, so a star leaves one screen and arrives on the
  next. "Arrange" lets you move and resize the screens in a small panel, with the real
  screens following, until the picture lines up across their edges (the bezels, a size
  difference, a gap between them); a guide of lines drawn across all of them shows where
  it doesn't. While spanning, a choice is for every screen.
- Comes with 48 stills besides the drifting images: Roman, Hubble and Webb pictures,
  spaceflight photographs and a few aircraft. Each keeps its publisher's credit, listed
  in [photos/CREDITS.md](photos/CREDITS.md).

## What is real and what is not

This is a picture to enjoy, not a scientific tool. Nothing here is a measurement of
mine: the distances are other people's estimates, each with a wide margin, and everything
built on them (which stars move, how fast, how far) is approximate. "True" in the Depth
row means "about what perspective would give", no more than that. If a number here is
off, it is off; the picture is the point.

**Taken from catalogues**

- Star distances come from ESA's Gaia mission (DR3), using the Bailer-Jones et al. (2021)
  distance estimates. A star moves only if Gaia sits on it in the image and its distance
  is known well enough. Each one takes the end of its distance range nearer the nebula,
  so it moves no faster than the data supports.
- The nebula's distance, 7,500 light-years, is the one published with the image. The
  whole nebula is treated as being at that one distance.
- The rate each star moves at is plain perspective for a camera travelling sideways.

**Invented or approximate**

- The camera's journey itself. At this scale a screen pixel is hundreds of times the
  distance from the Sun to the Earth, so the pan is hundreds of thousands of times the
  speed of light.
- Only about 9,600 of the 2.1 million stars found in the image move. The rest have no
  usable distance, or are too tangled with a neighbour to lift out, and stay with the
  nebula whatever their true distance.
- The nearest stars are slowed down so they glide instead of streaking past.
- The nebula's own relief (dark dust nearer, glowing gas farther) is a guess from
  brightness and is exaggerated so that it shows.
- Stars fade behind dust according to a dust map estimated by counting stars. It is a
  rough map.
- Where a star was lifted out, the hole is filled with sky texture copied from nearby.
  Those pixels are not what the telescope recorded.
- As the view travels, moving stars leave the places they were photographed and wrap
  around the image. The picture stops being an accurate map of the sky.
- "Deeper" and "Deepest" in the Depth row multiply the effect by 1.5 and 2.5.
- The figures the picker shows beside a choice (how much of the image is on screen, how
  dark the sky gets) are rough guides worked out from the settings.

**Cosmic Cliffs**

The same rules, with these differences:

- The distance used is 7,600 light-years, the one ESA/Webb publishes for the picture.
- Far fewer stars move: 77, of about 25,800 star shapes found. Gaia lists 400 stars in
  the field; 240 have a distance good enough to give a rate, 31 of those are too slow to
  bother moving, and 130 are kept still because they could not be lifted cleanly. Webb's
  stars are broad, with long spikes, and many sit on uneven cloud or tangle with a
  neighbour. Four of the 130 were held still by hand after looking at the result.
- About 310 faint stars that sit inside a moving star's glow or on its spikes travel
  with it, at its rate. Nothing was measured for them.
- The sky behind a lifted star is filled by carrying its surroundings smoothly across
  the hole, with grain copied from nearby. In a few places a faint trace of a spike, or
  a patch a little too smooth, shows once the star has moved away.
- The relief uses the same rule as Gum 31 (dark is nearer). For an infrared picture
  that is even more of a guess.

## How it was made, and AI

- The code was written entirely by AI coding assistants, directed and tested by
  one person. It has unit tests for the motion sums and the star handling. It has not
  had a line-by-line human review.
- No AI touches the picture. Stars are found by their shape with ordinary image
  processing, distances come from Gaia, and nothing is generated or depth-estimated by a
  model.
- The figures in this file were measured on the author's machine and will differ on
  yours.

## What it needs

- Omarchy 4 (written and tested on 4.6, Hyprland 0.57).
- 500 MB of disk for the standard tiles and the stills, 1.4 GB with full detail.
- `curl` and `tar` for `setup`, which Omarchy already has.
- With depth on: about 200 MB of memory in the shell and 450 to 650 MB of GPU memory
  for one screen. Every further screen adds its own: two simulated screens with depth
  came to about 300 MB and 1.5 GB over the shell without Omadrift, a little more when
  they share one picture. The picker shows the whole shell's figures as it runs.

Tested on one AMD laptop (Radeon 890M, 2880 × 1920 at 120 Hz) and briefly on Intel Arc.
Not tested on Nvidia or on other Hyprland setups. The picker, the per-screen choices and
a picture across screens have been used on one pair of real screens (that laptop with a
second panel beside it) and otherwise only with simulated ones: two at a time, none of
them rotated, never three.

## What it costs to run

On the AMD laptop above, on battery, with the desktop in view: 1.4 W more than a still
desktop at the default setting, and 0.3 to 0.7 W more on "Efficient". Covered by a window
it stops.

## Install

```bash
omarchy plugin add https://github.com/mr-bad-look/omadrift --enable
~/.config/omarchy/plugins/mr-bad-look.omadrift/setup
```

The first line adds the plugin and puts its button on the bar. The second fetches Gum
31's tiles (about 400 MB) and the stills (about 100 MB) from this project's releases,
checks them against the checksums kept in this repository, and unpacks them into
`~/.local/share/omadrift`. The drift appears by itself once they are there.

Updating from an earlier version: update the plugin, run `setup` again for the new
stills, and restart the shell once (`omarchy restart shell`) so the picker loads.

The standard tiles go up to half zoom, which is the default. For the "Full detail" zoom,
fetch the rest (about 890 MB more):

```bash
~/.config/omarchy/plugins/mr-bad-look.omadrift/setup --full
```

For the second drifting image, Webb's Cosmic Cliffs (59 MB):

```bash
~/.config/omarchy/plugins/mr-bad-look.omadrift/setup cosmic-cliffs
```

`setup --check` says what is on the machine and fetches nothing.

Omadrift changes nothing else on the machine. It does not edit your Hyprland or shell
config: the one layer rule it needs is given to the running Hyprland each time the shell
starts. Apart from `setup`, which you run yourself, it never uses the network.

## Remove

```bash
omarchy plugin remove mr-bad-look.omadrift
rm -r ~/.local/share/omadrift ~/.config/omadrift
```

The first line takes the plugin and its button off, and the stock wallpaper shows again.
The second deletes the tiles and your settings. `~/.local/state/omadrift-clock.json`
remembers where the view had got to; delete it too if you like.

## Build it yourself

To make the tiles from the original image, or to use another image, see
[BUILDING.md](BUILDING.md). How it all works is written up in
[docs/HOW-IT-WORKS.md](docs/HOW-IT-WORKS.md).

## Credits

- **Image:** Gum 31, NASA's Nancy Grace Roman Space Telescope (STScI release 2026-211a).
  Image: NASA, STScI, Caltech/IPAC. Image processing: Joseph DePasquale (STScI), Alyssa
  Pagan (STScI), Robert L. Hurt (Caltech/IPAC), Dario Fadda (STScI), Maxime Rizzo
  (NASA-GSFC). The tiles in this project are a modified copy: stars have been cut out,
  moved and the sky behind them filled in.
- **Image:** "Cosmic Cliffs" in the Carina Nebula (NIRCam), James Webb Space Telescope.
  Credit: NASA, ESA, CSA, and STScI. It is ESA/Webb's copy
  ([weic2205a](https://esawebb.org/images/weic2205a/)), used under
  [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The tiles are a modified
  copy in the same way: stars cut out, moved, and the sky behind them filled in.
- **Stills:** reduced copies of pictures published by NASA, STScI, ESA/Hubble, ESA/Webb
  and the U.S. Air Force. Every one is listed with its credit, its terms and its source
  page in [photos/CREDITS.md](photos/CREDITS.md), which also travels in the stills'
  archive, and the picker shows the credit beside the picture. The Hubble and Webb
  pictures are ESA's copies, used under
  [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/); the rest were published by
  NASA, STScI and the U.S. Air Force with no copyright claimed, on the terms listed
  there.
- **Distances:** ESA's Gaia mission (DR3) and the Bailer-Jones et al. (2021) distance
  catalogue, from ESA's Gaia Archive. Credit: ESA, Gaia DPAC. This work has made use of
  data from the European Space Agency (ESA) mission Gaia
  (https://www.cosmos.esa.int/gaia), processed by the Gaia Data Processing and Analysis
  Consortium (DPAC, https://www.cosmos.esa.int/web/gaia/dpac/consortium). Gaia data are
  distributed under [CC BY-NC 3.0 IGO](https://creativecommons.org/licenses/by-nc/3.0/igo/).
  No catalogue data is redistributed here, but which stars move, and how fast, was
  worked out from it.
- **The idea** of moving stars by their catalogued distances comes from astronomers' own
  parallax tools, such as [starfield3d](https://github.com/km6am/starfield3d).
- **The picker's look** follows the image picker of the [Omarchy](https://omarchy.org)
  shell, by David Heinemeier Hansson, Ryan Hughes and contributors (MIT): the row of
  slanted cards is adapted from it (see
  [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md)), and the picker is drawn with the
  shell's own colours and components. Omarchy's picker in turn replaced
  [skwd-wall](https://github.com/liixini/skwd-wall) by liixini, which has a sliced
  picker of its own.
- **Tiles and stills** are cut and resized with [libvips](https://www.libvips.org), in
  the Deep Zoom layout.

This project is not affiliated with, sponsored by or endorsed by NASA, ESA, CSA, STScI,
AURA, Caltech/IPAC, JPL-Caltech, the Space Science Institute, the Gaia DPAC, the U.S. Air
Force, the U.S. Department of Defense (Department of War), the U.S. National Archives or
Omarchy, nor by any person or institution named in a credit or appearing in a
photograph. The appearance of U.S. Department of War (DoW) visual information does not
imply or constitute DoW endorsement.

## Licence

Code: MIT, see [LICENSE](LICENSE). The images the tiles are made from and the stills are
not covered by it and keep their own terms, above. The star layers in the tiles were
sorted using Gaia data, which is licensed for non-commercial use: treat the tile
archives as non-commercial too.
