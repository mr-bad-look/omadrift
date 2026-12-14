# How Omadrift works

Omarchy shell service `mr-bad-look.omadrift`. It pans very slowly and smoothly across an image far
larger than the screen, such as STScI's 45680×28406 Gum 31 print TIFF (2.2 GB on disk,
3.9 GB decoded), without ever loading the image whole.

## How it stays cheap

- **Tiles, not the image.** `make-tiles` cuts the image once into a Deep Zoom pyramid of
  512 px JPEGs (`vips dzsave`, about 11 s and 680 MB of memory for the Gum 31 TIFF; 600 MB
  on disk). The shell decodes only the tiles under the screen, a screenful plus one row
  and column: 35 tiles, about 35 MB, on a 2880×1920 panel. Decoding the TIFF itself would
  take 3.9 GB, and no GPU accepts a texture that size anyway.
- **One cheap pass per frame.** The tiles are drawn once, pixel for pixel, into an
  offscreen texture, and a single full-screen pass (`drift.frag`) samples it at the view's
  position, by fractions of a pixel. Everything that pass would have to work out per pixel
  is done ahead, when the tiles in view change (every few minutes): the base is kept with
  its blacks already deepened and in linear light, as half floats (`prep.frag`), so one
  read with the GPU's own filter is the whole blend, the same blend the pass used to do by
  hand with four reads and a dozen `pow` calls.
- **Stars only where there are stars.** The star bands are black almost everywhere. A
  small map says which 16 px blocks of each band hold any light (`occupancy.frag`), and
  the vertex shader (`drift.vert`), run over the screen as a mesh of 16 px cells, marks
  which bands are near each cell. Pixels elsewhere never touch a band. The nebula's relief
  takes its three settling steps at the mesh's corners too, and one per pixel.
- **60 frames a second, not more unless asked.** Redraws are in step with the display's
  frames. On a 120 Hz display the default draws every other frame, on a steady beat
  (`drift status` reports the pacing); `quality: full` draws every frame.
- **Or only as often as it moves.** The cost goes almost exactly with the number of
  redraws, and a slow drift doesn't need 60 of them a second. `quality: efficient` redraws
  just often enough that the fastest thing on screen moves a third of a pixel between
  redraws, 20 to 60 times a second: at 2 px/s with depth that is 40, and flat it is 20.
  `light` does the same with one layer.
- **One sum a frame.** Where the view is, the camera's loop and dolly, and where each
  layer's texture sits are worked out in one call a redraw and handed to the pass as three
  values. As a chain of bindings, a value per plane, the same sums took 15% of a processor
  core with depth on; now 4%, the same as flat.
- **Nothing drawn underneath.** The window is opaque and says so, so the compositor
  skips the stock wallpaper's layers under it, and a video wallpaper playing there (OWE)
  is paused while every screen shows the drift or a still (`owe pause`, undone when one
  goes back to the wallpaper; a pause you made by hand is left alone).
- **Memory given back.** When a drift's window goes (a still chosen instead, Omadrift
  switched off), the graphics driver keeps its memory, well over a gigabyte, until the
  shell next draws a new window. So Omadrift draws one for a moment a few seconds later:
  eight pixels in a corner, all but clear.
- **One thing that must not be done.** Qt Quick follows every update of an offscreen
  texture with a second, identical frame. So nothing may be redrawn offscreen per frame:
  a per-frame mask texture, or drawing at half resolution and scaling up, each doubled
  the cost here.
- **Still when unseen.** While a tiled or fullscreen window covers the workspace, the view
  stops and costs nothing. It carries on from the same spot when the desktop shows again,
  and its place is saved in `~/.local/state/omadrift-clock.json`, so restarts don't make
  it jump either.
- **Never onto black.** `content_rect.py` (run by `make-tiles`) finds the largest rectangle
  of the image with no empty border, and the path stays inside it. For Gum 31 that keeps
  77% of the image and avoids the mosaic's jagged black notches.

Measured on one laptop (AMD integrated graphics, Radeon 890M, 2880×1920 at 120 Hz) with
`bench.py`, which samples the kernel's per-process GPU time, the GPU's clock and the
laptop's power draw while a setting is applied, and puts the settings back. "GPU busy" is
what a monitor shows; the GPU runs at a fraction of its clock at this load, so the same
work at full clock is the second figure.

With the desktop in view, on battery, at 2 px/s (the fastest stars at 12 px/s):

| | redraws | GPU busy | at full clock | laptop draw | above still | shell CPU |
|---|---|---|---|---|---|---|
| the drift held still | none | 2% | 0.5% | 4.0 W | | 1% of a core |
| `light`, or `efficient` flat | 20 a second | 10% | 2.5% | 4.3 W | 0.3 W | 7% |
| `efficient`, depth | 40 | 18% | 4.4% | 4.7 W | 0.7 W | 9% |
| `balanced` (default), flat | 60 | 23% | 6.0% | 5.1 W | 1.1 W | 9% |
| `balanced` (default), depth | 60 | 26% | 6.9% | 5.4 W | 1.4 W | 10% |
| `full`, depth | 120 | 33% | 9.1% | 6.7 W | 2.7 W | 11% |

Kept moving under a tiled window (`behindWindows`), on mains, before `efficient` and the
one sum a frame: the worst case, since the compositor then redraws the windows on top of
every frame as well.

| | GPU busy | at full clock | laptop draw | shell CPU |
|---|---|---|---|---|
| the drift held still | 7% | 2% | 5.5 W | 1% of a core |
| drift off, the looping video wallpaper playing | 24% | 11% | 9.8 W | 1% |
| `light`: 60 fps, one layer | 24% | 11% | 10.2 W | 6% |
| `balanced` (default): 60 fps, depth | 27% | 13% | 11.2 W | 9% |
| `full`: 120 fps, depth | 32% | 18% | 13.7 W | 12% |
| before this work: 120 fps, depth, video playing underneath | 51% | | 23.0 W | 14% |

So in that worst case it costs about what the video wallpaper it replaces does, and under
half of what it did; counted from the still desktop, 5.7 W where it was 17.5 W. In view,
where it normally runs, it is 1.4 W above the still desktop at 60 redraws a second, and
the cost follows the redraws: one pass here and one in the compositor for each, the two
about equal. That is why `efficient` halves it. The new pass was compared with the old on
the same frozen view: of 1.96 million pixels none differs by more than 4 levels in 255,
and 168 by more than 1; the one sum a frame changed no pixel by more than 1.

Covered by a window and not told to keep moving, it stops and costs nothing. Deeper blacks
add nothing measurable. Memory: `light` holds about 40 MB more in the shell than no drift
at all; depth, with seven star bands each needing its own tiles and a screen-sized
texture, about 200 MB, and some 450 to 650 MB of the GPU's share of memory.

## Depth and blacks

**Depth** gives the picture real depth: stars sit at their catalogued distances
(estimates, each with a wide margin), as in
astronomers' own parallax tools ([starfield3d](https://github.com/km6am/starfield3d),
DeepParallax), not a guess from a picture-trained depth model. (DeepParallax's own docs
say AI depth "rarely yields good results in deep-sky images".)

The pan is taken as the camera travelling sideways past the nebula, and everything moves
as perspective says it would. Something at distance Z slides across the view Zn / Z times
as fast as the nebula at Zn, so against the nebula it moves at **Zn / Z - 1 times the
pan**: a star at half the nebula's distance at the pan's own speed again, one at twice its
distance lagging at half of it. Sideways travel changes nothing's size or brightness. At
Gum 31's 2,300 pc an image pixel is 253 AU and a 2,880 px screen spans 11.5 light-years
of nebula at full detail (at the default half zoom, 506 AU and 23 light-years). `depth` exaggerates the whole thing: 1 is true, 1.5 and 2.5 the picker's Deeper and
Deepest. A small camera loop (60 s) and dolly (97 s) on top keep the layers moving
against each other when the view holds still; neither adds to the pan, so the crossing
time stays what speed and zoom make it.

- **Stars** found in the image itself, by shape (`detect_stars.py`), move only where a
  Gaia star sits on the peak and its distance is sure enough: each takes the end of its
  distance range nearer the nebula, so it moves only as fast as Gaia is sure of, and not
  at all if its range spans the nebula's distance, or if it is within about 5% of it.
  Stars Gaia can't see through the dust stay too, and so do the largest stars, whose
  halos are too big to lift out cleanly. The rest go into seven bands by rate (each star
  in a band moves at the band's median), from behind the nebula to the nearest, which
  are capped at 6 (about 330 pc), so they glide rather than streak. Because the travel
  goes on, stars come loose from where they were photographed: each band sits where it
  was photographed when the view is at the middle of its range, slides on from there,
  and wraps around the image.
- **The nebula** is the reference, at the distance in the image's AVM metadata (7,500
  light-years for Gum 31). A soft relief map, darker dust nearer and glowing gas farther
  (dark nebulae are dust in front of the light they block), gives it perspective about the
  screen's centre: its nearer parts are seen slightly magnified and pass a little faster,
  as if it were about 60 pc deep, a few times its real depth, since true depth would not
  show. The magnification is fixed to the screen rather than built up over the travel,
  so the nebula never tears.
- **Dust** hides what is behind it. Where dust is thick, fewer background stars shine
  through, so counting the 2.1 million detected stars gives a map of how much light gets
  through (star counts are the oldest way of mapping dust). A star behind the nebula is
  dimmed by the dust where it is now against the dust it was photographed through:
  sliding behind a dark lane it fades, and comes back on the other side.

Finding the stars: every local peak of the light above the sky, at half size, is judged
by shape, not just brightness. A star is concentrated (much brighter at its peak than a
few pixels out), round (it curves down equally in every direction, where a filament or
cloud edge doesn't), symmetric, and as narrow as the telescope's star image; bright stars
may be broader if round and symmetric, and saturated ones are recognised by their flat
tops. Each star's
footprint comes from a median profile around it, so a neighbour in the ring doesn't
stretch it, kept short of the next comparable star, and neighbours that stay put are cut
back out of a moving star's halo, so a cluster no longer travels with its brightest
member. Spikes go along only where a star has its own: one that fades away from the star,
not a brighter star's spike passing through.

Building it, once:

```bash
tools/star_depths.py fetch ~/Pictures/Full-Res-For-Print.tif ~/.local/share/omadrift/gum31-gaia.csv
tools/star_depths.py check ~/.local/share/omadrift/gum31-gaia.csv ~/.local/share/omadrift/gum31.dzi
tools/make-layers ~/Pictures/Full-Res-For-Print.tif gum31
```

`fetch` reads the image's sky position from its AVM tags (no plate solving needed) and
asks the Gaia archive for every star down to magnitude 19 in overlapping patches, about
five minutes when the archive is quiet (it has busy spells; the script retries with
back-off); only the field's public coordinates are sent. Distance ranges come from the
Bailer-Jones catalogue where the fetch includes them, otherwise from each parallax's own
precision. `check` confirms the stars
land on the image's stars. `make-layers` (about 25 minutes, most of it judging peaks, which
`REUSE_DETECTION=1` skips by taking the stars found last time; 60 GB of scratch in
`~/.cache` while it runs; the moving stars' masks are drawn as SVG in 2048 px strips,
since one file of the whole image takes the renderer most of an hour) separates starlight
from the nebula: it
estimates the sky behind the stars at quarter size (the 35th percentile over a 68 px
window) and takes what stands clearly above it. Then it cuts each plane's stars out by
their measured footprints, with rays along the twelve diffraction-spike directions (six
lines from the mosaic's two roll angles, measured from isolated bright stars) where a star
has spikes, a quarter longer and a little wider than measured, so all of each spike
travels with its star; fainter stars the rays pass over are cut back out and stay.

What a star leaves behind is sky. Under its whole mask, and along each of its own spikes
to 1.6 times the measured length (measuring stops short of the faint tail), the base takes
the sky's own texture from about 450 px away: detail above the sky estimate there, laid on
the sky estimate here. Each pixel takes it from whichever of four directions between the
spike lines has the least starlight, so it brings grain rather than pieces of halos and
spikes, and what bright points remain are clipped. The extended tails only clear the base;
the star carries just its measured spikes. Directions that weren't measured are left alone,
since every spike in the mosaic lies on the same six lines and an unmeasured direction is
often one where another star's spike crosses: clearing it cut that spike into dashes. For
the same reason a moving star leaves alone any spike along a line that carries another
star's spike through it (found from every star's measured spikes), and any spike measured
far longer than its others (more than three times its median), which has run along such a
line. The two can't be told apart there, and the moving star's short stub just blends into
the longer line, where a gap in it would show. A star tangled with a comparably bright neighbour, halos
overlapping, stays put, since lifting one out leaves half of the other. So the place a star
moved from has the same grain as the sky around it. A flat fill there showed as a pale
disc, and any part of the star left in place as a ghost with spikes. A star plane is
mostly black, so only its tiles with stars are written,
listed in `<name>-<band>.tiles.json`. Without `gum31-gaia.csv`, every star goes in one
plane floating in front.

For Gum 31 that finds 2.1 million stars among 2.4 million peaks; Gaia sits on 19,160 of
them, about 16,000 are sure enough to move, and 6,353 of those are tangled with a
neighbour and stay put, which leaves 9,598 moving. Their bands, with each band's median
rate:

| band | stars | rate | at speed 4, against the nebula |
|---|---|---|---|
| behind-far | 1,066 | -0.33 | lags 1.3 px/s |
| behind | 2,383 | -0.13 | lags 0.5 px/s |
| front | 1,142 | +0.10 | 0.4 px/s |
| front-2 | 1,739 | +0.26 | 1 px/s |
| front-3 | 1,819 | +0.61 | 2.4 px/s |
| near | 1,029 | +1.42 | 5.7 px/s |
| nearest | 420 | +3.63 | 15 px/s |

times the exaggeration (1.5 at Deeper). 373,607 neighbours of moving stars are cut out of
their halos and stay put. The dust map finds about 30% of the field clear.

**Blacks** deepens the dark sky without flattening the image: each pixel is scaled by its
own brightness to the power `blacks`, so the brightest channel `m` becomes `m^(1+blacks)`.
White stays white and nothing clips, and the channels keep their ratios, so stars and
nebula keep their colour and only the shadows sink. At `0.3` a typical patch of sky (16%
grey) drops to 58% of its brightness, at `0.6` to 33%, at `1` to 16%. It needs no new
tiles and can be changed freely.

## Install

The [README](../README.md) has the two commands. `omarchy plugin add` clones this
repository into `~/.config/omarchy/plugins/mr-bad-look.omadrift`: the repository is the plugin,
with its shaders already compiled (`*.qsb`), so nothing is built on the user's machine.
`setup` fetches the tiles, which are far too big for git, from a release.

The tiles come as two archives. `omadrift-gum31-standard.tar` holds every pyramid without
its finest level, and a small `gum31.pack.json` saying which level it stops at; the
service reads that and never zooms past it, and the picker greys out the Full zoom.
`omadrift-gum31-full.tar` holds the finest level of each pyramid, and `setup --full`
rewrites `gum31.pack.json` once it is unpacked. `setup` finds the release beside the
repository the plugin was cloned from (`OMADRIFT_TILES_URL` names another place, which
may be a `file://` folder), resumes a download that was cut short, and unpacks an archive
only if it matches the SHA-256 in `tiles/gum31.sha256`. `tools/pack-tiles` makes both
archives and that file.

The drift's own layer sits in front of the stock wallpaper's. Both are on the background
layer, and whichever was mapped last draws on top; Omarchy re-maps the stock one around
videos and intros, so the drift's is pinned in front with a Hyprland layer rule
(`order = -1`; a lower order is nearer the front). The service gives that rule to the
running Hyprland with `hyprctl eval` before it creates its windows, and again whenever
Hyprland re-reads its config, which forgets it. Nothing is written to the user's config.
The drift's window is opaque and appears only once its first screenful has decoded, and
the compositor fades it in. After `omarchy plugin update`, run `omarchy restart shell`,
since hot reload keeps the old QML.

The stock wallpaper stays underneath, a video one paused while it is hidden. The lock
screen keeps showing it, double-clicking the desktop still opens the picker, and turning
the drift off reveals it again.

## Bar button and picker

The plugin's button (󰧸, `BarWidget.qml`) is dim when the drift is off. Left-click turns
Omadrift on or off; off shows the usual wallpaper and frees the tiles. Right-click opens
the picker. The button works on a bar at any edge: on a left or right bar it is as wide
as the bar and one icon slot long.

The picker (`DriftPicker.qml`) is the plugin's overlay, shown straight over the desktop
the way Omarchy's own picker for themes and backgrounds is, and it stays loaded so it
opens at once. `omarchy-shell omadrift.menu toggle` opens it too, for a key binding
(the name is the old menu's, kept so existing bindings work). From the top:

- **The categories**, a ribbon of slanted tabs above the pictures: All, Drift (the drifting images and
  the glow of their colours), Space (the Roman, Hubble and Webb stills), Spaceflight and
  Aerospace. The row below holds the pictures of the one chosen. Click one, or press
  PageUp or PageDown from anywhere; Up from the pictures reaches the ribbon, where Left
  and Right change the category at once and Down goes back. The picker opens on All,
  with what the screen shows in the middle. Which stills go where is decided in one place
  (`CATEGORIES` and `GROUP_CATEGORY` in `Drift.js`, by the group each still has in the
  stills' index); a category with no pictures on the machine is left off the ribbon.
- **The pictures**, as a row of slanted cards: the drifting images (`images/index.json`,
  each with a small copy in `images/`), then the stills by group, then "Soft glow" and
  "Usual wallpaper" (which only "All" holds). Left and Right page through them, Home and
  End go to the first and the last, and the row has no ends: the picture in the middle
  has as many on its left as on its right. A drifting image whose tiles are not on the
  machine says so and gives its `setup` command. A picture paged to is only a preview:
  the plate under it says so and holds the **Apply** button, which names the screens it
  is for ("Apply to every screen", "Apply to DP-1"). Enter and a click on the middle
  card do the same. With nothing waiting, the same line says where the picture shows.
- **Every connected screen in miniature**, placed as the monitors are. A miniature shows
  what its screen shows now; once you page to another picture, the screens the choice is
  for show that one instead, tagged "preview", until it is applied. For a drifting image
  the miniature is the part of the image in view (or, for one not yet shown, the middle
  at the zoom it would start at), cut from the image's small copy. Click a screen, or
  press Tab or its number, to make choices for that screen alone; again for all.
- **The settings**: Speed, Depth, Zoom, Blacks, Quality, and the switches. Down from
  the pictures reaches them; a choice takes effect at once, for the picked screen or for
  all, with no Apply (a line above them says so). Choices that can't apply are greyed (Zoom beyond what the tiles or the screen
  allow, Depth without layers, everything when nothing drifts on the screens in
  question), and the line at the bottom says what the choice under the cursor does.
  Beside Speed and Depth stand the travel times of the setting in use: how long the view
  takes to cross the image, and the nearest stars the screen. Both are estimates.
- **What it costs**, at the right above the settings while the picker is open: the
  shell's memory, the graphics memory it holds and its share of the graphics card's
  time over the last two seconds. Omadrift runs inside the shell, so these are the whole
  shell's figures, the bar and other plugins included. The graphics figures are the
  kernel's per-client counters (`/proc/<pid>/fdinfo`), which Intel's and AMD's drivers
  keep; a driver that keeps none leaves them out.

With more than one screen there are two more switches. **Span screens** (`s`) shows one
picture, a still or a drifting image, across all the screens, and the miniatures then
sit as the screens do on the wall (see "One picture across several screens" below), each
showing its part: of a drifting image, the part it has in view now. Switching it on in
the picker takes away any picture a screen had of its own, and while it is on a choice
is for every screen: none can be picked to be set alone, which would take it out of the
picture. (A screen given its own picture in the settings file by hand is still left out.)
**Arrange** (`r`) is there while spanning is on: the cards and the settings go away and
a small panel in the middle of the screen shows the wall, so the screen's own edges stay
in view. Drag a screen to move it (it comes to rest against a neighbour's edge or level
with it; hold Shift to move it freely), and turn the wheel over it to resize it about
its centre. By keyboard, Tab or a screen's number picks one, the arrows move it one
wall unit (ten with Shift), `=` and `-` resize it by a thousandth (a hundredth with
Shift), and `0` or Reset puts every screen back where it sits by default. Every drift
holds still while the panel is open, and `g` or Guide draws one pattern over the spanned
screens' pictures, laid out on the wall: a grid of squares, slanted lines and circles.
Where a screen is placed wrong the lines break at its edge, and where its size is wrong
its squares are not the size of its neighbour's. The real
screens follow as you go; the settings file is written when a drag ends or the keys
rest. Esc, Enter, Done or a click outside the panel goes back to the picker.

Apply (or Enter, or a click on the middle card) shows the picture and leaves the picker
open; Esc or a click outside closes it. The picker reads what the screens are doing straight from
the service and edits only the settings file (`DriftState.qml`, `Drift.withSettings`).
Without a settings file the service runs on its defaults, and the first change writes
one. If another window of the shell comes or goes while the picker is open (a screen's
background being replaced does that), the picker can lose the keyboard for an instant;
it lets go and takes hold of it again by itself.

## Settings

`~/.config/omadrift/config.json`, followed live. Everything is shared by all screens
unless a screen has its own value under `monitors`:

```json
{
  "show": "drift",
  "image": "gum31",
  "zoom": 0.5,
  "monitors": {
    "DP-1": { "show": "photo", "photo": "earthrise" },
    "DP-2": { "image": "cosmic-cliffs", "zoom": 1 }
  }
}
```

One still across two screens, the second moved and made a little smaller so the picture
lines up:

```json
{
  "show": "photo",
  "photo": "carina-nebula",
  "span": true,
  "wall": {
    "DP-2": { "x": 1470, "y": -60, "scale": 0.92 }
  }
}
```

| key | default | |
|---|---|---|
| `enabled` | `true` | false shows the usual wallpaper everywhere and frees the tiles |
| `show` | `drift` | what a screen shows: `drift`, `photo` (a still), `glow` (a soft blur of the drift image's colours) or `wallpaper` (nothing: Omarchy's own background) |
| `image` | `gum31` | the drifting image, by name: its tiles are `~/.local/share/omadrift/<name>.dzi` |
| `source` | | instead of `image`, the path of a pyramid from `make-tiles` |
| `photo` | first | which still, by name from `photos/index.json` beside the tiles |
| `zoom` | `0.5` | 0.5 = half resolution, 1 = full (a smaller patch of sky in finer detail), …; never wider than fills the screen. With a drifting image spanned it is the sharpest screen's zoom, and never wider than keeps all the spanned screens on the image |
| `speed` | `2` | fastest the view moves, in screen pixels per second; 0 holds it still (depth, if on, keeps moving) |
| `quality` | `balanced` | `full` every frame the display shows; `balanced` 60 a second, the same picture; `efficient` as often as the motion needs, 20 to 60 a second; `light` the same and one layer, whatever `depth` says |
| `depth` | `1` | how much to exaggerate real perspective: 1 true, 0 flat (the picker offers 1, 1.5, 2.5); flat for an image without layers from `make-layers`. Values above 4, from older versions, count as 1.5 |
| `blacks` | `0` | deepens the blacks: 0.3 a little, 1 a lot |
| `monitors` | | per-screen values, by monitor name: any of `show`, `image`, `source`, `photo`, `zoom`, `speed`, `depth`, `blacks`, `quality` |
| `span` | `false` | one picture, a still or a drifting image, across the screens that share a choice (those with no `show`, `image`, `source` or `photo` of their own under `monitors`), each showing its part. With fewer than two such screens it changes nothing. For a drifting image the shared `zoom`, `speed`, `depth` and `quality` then hold for all of them, whatever `monitors` says; `blacks` stays each screen's own. The soft glow is not spanned |
| `wall` | | where screens sit on the wall the spanned picture is laid over, by monitor name: `x`, `y` (the top left corner) and `scale` (0.25 to 4). Only screens moved from where they sit by default need an entry; the picker's Arrange, once any screen is moved, writes one for every screen, so that the arrangement holds whichever screen is listed first |
| `paused` | `false` | hold everything still (as `omarchy-shell omadrift pause`, but kept across restarts) |
| `pauseVideoWallpaper` | `true` | pause a video wallpaper (OWE) hidden under the drift while it shows |
| `behindWindows` | `false` | keep drifting under tiled windows too |

Settings from before the picker (`screens`, the list of monitors that drift, and
`elsewhere`, what the others show) are still read, and are rewritten in the new form the
first time the picker changes something.

**Several monitors.** Each screen has a scene of its own in the service: its plan (the
shared settings with its own laid over), its image and its windows. A screen that doesn't
drift costs nothing: with `wallpaper` Omadrift draws nothing there (a video wallpaper
keeps playing on it), and a still or the glow is one picture in a window of its own,
drawn once; a change of still fades from one to the other. Stills marked `"fit":
"whole"` in the index (the whole Earth, Saturn) are shown entire on black instead of
filling the screen. The glow is the drift image's smallest whole tile, cut to the picture
inside the mosaic's border, blurred and dimmed. The stills come with `setup`
(`tools/make-photos` builds the archive from `photos/sources.json`, and writes
`photos/CREDITS.md`).

**One picture across several screens.** With `span` on, the screens that share a choice
are laid out on a wall, measured in the pixels of a screen at scale 1: a screen's
rectangle is its `x`, `y`, and its width and height in logical pixels times its `scale`.
The still is fitted to the box around those rectangles, filling it (or, for a still
marked `"fit": "whole"`, shown entire on black inside it), and each screen shows the
part of it under its own rectangle. So moving a screen on the wall moves the picture
behind it, and a larger `scale` makes the screen cover more of the picture, which is
what a physically larger screen should do. A screen with a picture of its own is not
part of this and shows that picture as it always did.

By default the screens sit on the wall as the compositor has them. Where the compositor
reports a believable physical size for the screens, a screen's default `scale` is its
size in millimetres per logical pixel against the first such screen's, and screens that
touch keep touching, slid along the shared edge in proportion. These sizes come from
the monitors themselves and are often rounded or wrong, and they know nothing of bezels
or of a gap between two screens, so the default is a starting point and Arrange is
there to finish it by eye. `omarchy-shell omadrift status` reports, for each screen,
its rectangle on the wall, whether it is part of the span, and the size it was told.

Every screen in the span decodes the still at one size, the box's size in the pixels
of the finest screen, because the picture is cropped to whole pixels of the decoded
copy and two different copies would sit a fraction of a pixel apart at the seam.

**A drifting image across them.** The spanned screens share one camera. The box around
their rectangles travels over the image as a single screen's view does, and each screen
shows the part of that view under its own rectangle. The zoom is set on the sharpest
screen, the one with the most pixels to a wall unit: it draws its level of the pyramid
pixel for pixel, as a screen on its own does, and that settles how much of the image a
wall unit covers. Every other screen shows the same. It takes the level at or just
finer than it needs and draws it smaller, between half size and full, blended by the
graphics card in the one pass that draws the screen. A screen whose share comes to a
whole level (a scale-1 monitor beside a scale-2 laptop panel, at their default sizes)
is pixel for pixel too. The zoom never goes wider than keeps the whole box on the
image, so a wide wall may hold it closer than one screen alone would be.

Everything that moves is worked out once for the box, in the sharpest screen's pixels,
and converted for each screen: the travel, the camera's loop, each plane's slide. The
dolly and the relief work about the middle of the box and not each screen's own, so a
star leaving one screen arrives on the next where it should, at any depth. The screens
also share one clock, saved beside each screen's own, and where the view is depends on
the time alone: each screen redraws on its own display's beat and asks where the camera
is at that moment, so screens that redraw at different rates cannot creep apart. The
group moves while any of its screens has its desktop in view and eases to a stop when
all are covered or the drift is paused; a covered screen stops redrawing and takes the
camera's place the moment it is uncovered.

A screen drawn smaller than its level keeps more of it loaded (up to four times its own
pixels) and its stars are a little softer than on a screen drawn pixel for pixel. When
a change would have a screen load other tiles (another level as it is resized in
Arrange, a screen plugged in or out), the screens keep the picture they had until the
new tiles are in, as for a change of zoom. With one of two spanned screens unplugged,
the one left drifts by itself again, from where its own clock had it. `status` reports
the group under `span.drift` (the sharpest screen, the zoom, the box, the clock) and,
for each screen, the level it draws and at what scale.

The figures the picker shows beside a choice, the distances behind the depth, and the
sizes the screens report, are approximations: good enough to choose by, not to quote.

When a window covers the desktop, or the drift is paused, the view eases to a stop over
1.5 seconds and eases away again afterwards, rather than cutting off.

Changing the image, the zoom, or depth between flat and on reloads every tile in view.
The screen keeps the picture it had until the new tiles have decoded, then fades to them,
rather than showing black in between.

Each axis crosses at a steady speed and eases through the turn at each edge over the
last few minutes, like a ball rolling between soft walls. At half resolution and 2 px/s,
crossing Gum 31 once takes about 2.4 hours. The vertical axis runs slower by the plastic
number, an irrational ratio, so the path never repeats.

## Controls

```bash
omarchy-shell omadrift status    # where it is, what it has loaded, whether it is moving
omarchy-shell omadrift pause     # hold still until resume (not saved across restarts)
omarchy-shell omadrift resume
omarchy-shell omadrift toggle
```

## Tests

```bash
node tools/test_drift.cjs
python3 -m unittest discover -s tools -p 'test_*.py'
```

And what it costs, on the machine itself (see the script's header):

```bash
tools/bench.py "balanced" '{"enabled": true, "behindWindows": true}'
```
