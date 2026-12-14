// Pure maths for the drift background: the tile pyramid, the path the view
// takes, and which tile each slot shows. Also loaded by node for tests.

// The fields of a Deep Zoom .dzi descriptor, or null when it is not one this
// renderer can draw (tiles must not overlap).
function parseDzi(text) {
  var s = String(text || "")
  function attr(name) {
    var m = s.match(new RegExp("\\b" + name + "\\s*=\\s*\"([^\"]*)\""))
    return m ? m[1] : null
  }
  var width = parseInt(attr("Width"), 10)
  var height = parseInt(attr("Height"), 10)
  var tileSize = parseInt(attr("TileSize"), 10)
  var overlap = parseInt(attr("Overlap") || "0", 10)
  var format = attr("Format")
  if (!(width > 0 && height > 0 && tileSize > 0) || overlap !== 0) return null
  if (!format || !/^[a-z0-9]+$/i.test(format)) return null
  return { width: width, height: height, tileSize: tileSize, format: format }
}

// Deep Zoom halves the image per level until it is one pixel, so the full
// image is level ceil(log2(longest side)).
function maxLevel(width, height) {
  return Math.ceil(Math.log(Math.max(width, height)) / Math.LN2)
}

// The level to draw for a scale (1 = one image pixel per screen pixel,
// 0.5 = half that), rounded to the nearest level the pyramid has.
function levelFor(info, scale) {
  var top = maxLevel(info.width, info.height)
  var s = Number(scale)
  if (!(s > 0)) s = 1
  var down = Math.round(-Math.log(Math.min(s, 1)) / Math.LN2)
  return Math.max(0, top - Math.max(0, down))
}

// The pixel size of a level and how many tiles it has across and down.
function levelSize(info, level) {
  var shift = Math.pow(2, maxLevel(info.width, info.height) - level)
  var w = Math.ceil(info.width / shift)
  var h = Math.ceil(info.height / shift)
  return { width: w, height: h, cols: Math.ceil(w / info.tileSize), rows: Math.ceil(h / info.tileSize) }
}

// How sharply the view turns at each edge: 0 would make each axis a sine,
// which crawls for much of the way and nearly stops near the edges; 1 a hard
// bounce. At 0.995 it holds at least 90% of its speed 87% of the time and
// eases through each turn over a few minutes.
var ROUNDING = 0.995

// The time for one trip there and back along an axis.
function period(travel, speed, stretch) {
  return Math.PI * travel * ROUNDING / (speed * Math.asin(ROUNDING)) * (stretch > 0 ? stretch : 1)
}

// Where the view's top-left edge is along one axis at time t (seconds), in
// level pixels, fractions included: the view glides rather than stepping a
// whole pixel at a time. It crosses at a steady `speed` (pixels per second)
// and rounds off each turn, a triangle wave with soft corners. An image
// narrower than the screen sits centred (a negative offset, whole pixels) and
// does not move.
function axis(t, imageSpan, screenSpan, speed, stretch, phase) {
  return axisAt(t * (speed > 0 ? speed : 1), imageSpan, screenSpan, stretch, phase)
}

// The same, by how far the view has travelled (in pixels at full speed)
// rather than for how long: the pan keeps its place when the speed changes,
// and holds still at speed 0.
function axisAt(distance, imageSpan, screenSpan, stretch, phase) {
  var travel = imageSpan - screenSpan
  if (travel <= 0) return -Math.floor(-travel / 2)
  var phi = 2 * Math.PI * distance / period(travel, 1, stretch) + (phase || 0)
  var x = travel / 2 * (1 + Math.asin(ROUNDING * Math.sin(phi)) / Math.asin(ROUNDING))
  return Math.max(0, Math.min(travel, x))
}

// Depth is real perspective for a camera travelling sideways: the pan. Each
// layer has a rate, how fast it slides against the nebula as a share of the
// pan (Zn / Z - 1 for something at distance Z, the nebula at Zn: 1 at half
// the nebula's distance, -0.5 at twice it), times the chosen exaggeration;
// that product is the layer's factor. Stars keep sliding as long as the view
// travels, so they come loose from where they were photographed: a plane is
// where they are when the view is at the middle of its range (travelOrigin),
// moved on by factor times how far the view is from there, and wraps around
// the image.
function travelOrigin(area, screenW, screenH) {
  return { x: area.x + (area.width - screenW) / 2, y: area.y + (area.height - screenH) / 2 }
}

// Where a plane at `factor` is seen from, in level pixels: the view, plus its
// slide against the nebula from the travel and from the camera's loop.
function planeView(view, origin, camera, factor) {
  var f = Number(factor) || 0
  return { x: view.x + f * (view.x - origin.x + camera.x), y: view.y + f * (view.y - origin.y + camera.y) }
}

// Planes wrap around after a whole number of tiles at every level down to a
// sixteenth: the image's size rounded up to 16 tiles at full size. The empty
// strip that rounding adds is crossed like a patch of sky without stars.
var WRAP_LEVELS = 4

function wrapTiles(info, level) {
  var unit = info.tileSize * Math.pow(2, WRAP_LEVELS)
  var shift = Math.pow(2, maxLevel(info.width, info.height) - level)
  return {
    cols: Math.max(1, Math.ceil(Math.ceil(info.width / unit) * unit / shift / info.tileSize)),
    rows: Math.max(1, Math.ceil(Math.ceil(info.height / unit) * unit / shift / info.tileSize))
  }
}

function wrapIndex(i, n) {
  return ((i % n) + n) % n
}

// On top of the pan, the camera also circles on a small loop and eases in and
// out (a dolly), so the layers keep moving against each other even when the
// view holds still. Both are camera motions too, so each layer follows by its
// factor. The loop's horizontal and vertical periods differ by an irrational
// ratio, so it wanders rather than tracing one ellipse. Neither adds to the
// pan: the view still crosses the image at the set speed.
var SWAY_PERIOD = 60    // seconds for one horizontal swing
var LOOP_PX = 4         // the loop's reach, in pixels per unit of factor

function sway(t, amplitude, phase) {
  if (!(amplitude > 0)) return { x: 0, y: 0 }
  var a = 2 * Math.PI * t / SWAY_PERIOD + (phase || 0)
  return { x: amplitude * Math.sin(a), y: amplitude * 0.7 * Math.sin(a * 0.6180339887 + 1.3) }
}

// The dolly: nearer layers grow and shrink about the screen's centre more
// than farther ones. Returns the scale change per unit of factor, at most
// `amount`, with a period unrelated to the loop's, so the two never fall into
// step.
// The view eases to a stop when a window covers it or it is paused, and eases
// away again, over this long: ramp goes 0..1 in a straight line and the speed
// follows the smooth curve below, so it neither snaps nor lurches.
var EASE_SECONDS = 1.5
function ease(ramp) {
  var x = Math.min(1, Math.max(0, ramp))
  return x * x * (3 - 2 * x)
}
function rampToward(ramp, moving, dt) {
  var step = dt / EASE_SECONDS
  return moving ? Math.min(1, ramp + step) : Math.max(0, ramp - step)
}

var DOLLY_PERIOD = 97      // seconds for one push in and back
var DOLLY_AMOUNT = 0.002   // 0.2% per unit of factor

function dolly(t, amount, phase) {
  if (!(amount > 0)) return 0
  return amount * Math.sin(2 * Math.PI * t / DOLLY_PERIOD + 0.7 * (phase || 0))
}

// The fastest anything on screen moves, in pixels per second; 0 when nothing
// does, and the drift can stop redrawing. That is the nearest plane, which
// slides at (1 + factor) times the pan, plus its share of the loop and the
// dolly at the screen's corner.
function fastest(speed, maxFactor, halfDiagonal) {
  var f = Math.abs(Number(maxFactor) || 0)
  var pan = speed > 0 ? speed : 0
  return pan * (1 + f) + f * (LOOP_PX * 2 * Math.PI / SWAY_PERIOD * 1.3
                              + DOLLY_AMOUNT * (halfDiagonal || 0) * 2 * Math.PI / DOLLY_PERIOD)
}

// The part of a level the view may cover: the image's content rectangle (from
// make-tiles, in full-resolution pixels), scaled to the level and rounded
// inwards, or the whole level when there is none.
function contentAt(info, level, content) {
  var size = levelSize(info, level)
  var c = content
  // A sidecar written by hand may lack a number; then the whole level it is.
  var sound = !!c && [c.x, c.y, c.width, c.height].every(function(v) { return typeof v === "number" && isFinite(v) })
  if (!sound || !(c.width > 0 && c.height > 0)) return { x: 0, y: 0, width: size.width, height: size.height }
  var shift = Math.pow(2, maxLevel(info.width, info.height) - level)
  var x0 = Math.max(0, Math.ceil(c.x / shift)), y0 = Math.max(0, Math.ceil(c.y / shift))
  var x1 = Math.min(size.width, Math.floor((c.x + c.width) / shift))
  var y1 = Math.min(size.height, Math.floor((c.y + c.height) / shift))
  if (x1 <= x0 || y1 <= y0) return { x: 0, y: 0, width: size.width, height: size.height }
  return { x: x0, y: y0, width: x1 - x0, height: y1 - y0 }
}

// Both axes, within the content rectangle. The vertical period is stretched by an irrational factor so the
// path never closes on itself: over a day or two it wanders the whole image.
var VERTICAL_STRETCH = 1.324717957244746   // the plastic number

function viewAt(distance, area, screenW, screenH, phase) {
  return {
    x: area.x + axisAt(distance, area.width, screenW, 1, phase),
    y: area.y + axisAt(distance, area.height, screenH, VERTICAL_STRETCH, phase * 1.618)
  }
}

// Everything that moves from one redraw to the next, worked out in one go:
// the view, the camera's loop and dolly, and for the base and each plane the
// first tile in view and where the screen's top-left falls in its texture.
// One call a frame is the shell's whole share of the work; done as a chain
// of bindings, one per value, it took several times the processor time.
//   p: { area, screenW, screenH, phase, tile, margin, layered, origin (the
//        travel origin), factors (one per plane, null for none), wrapW, wrapH }
// Returns { view, camera, dolly, first: [base col, row, plane 1 col, row...],
//   base: [x, y] the screen's top-left in the base's texture,
//   planes: four numbers a plane, the same in the plane's texture (x, y) and
//   in the plane's whole wrapped image (x, y) }.
//   p.span, for a screen sharing one drifting image with others (spanDrift):
//        { area, boxW, boxH, offX, offY, unit }. The view is then the
//        group's (the box all of them fill, travelling over `area`), moved
//        on by this screen's place in the box, and everything is worked out
//        in the pixels of the sharpest screen's level and brought to this
//        screen's own by `unit`: the same sums on every screen, so the
//        picture meets at the seams. `distance` is then in those pixels too,
//        and p.origin is not used.
function frame(distance, t, p) {
  var view, cam, origin = p.origin
  if (p.span) {
    var g = p.span, u = g.unit
    var box = viewAt(distance, g.area, g.boxW, g.boxH, p.phase)
    var mid = travelOrigin(g.area, g.boxW, g.boxH)
    var loop = sway(t, p.layered ? LOOP_PX : 0, p.phase)
    view = { x: (box.x + g.offX) * u, y: (box.y + g.offY) * u }
    origin = { x: (mid.x + g.offX) * u, y: (mid.y + g.offY) * u }
    cam = { x: loop.x * u, y: loop.y * u }
  } else {
    view = viewAt(distance, p.area, p.screenW, p.screenH, p.phase)
    cam = sway(t, p.layered ? LOOP_PX : 0, p.phase)
  }
  var tile = p.tile
  var col = firstTile(view.x - p.margin, tile, false)
  var row = firstTile(view.y - p.margin, tile, false)
  var first = [col, row]
  var planes = []
  for (var i = 0; i < p.factors.length; i++) {
    var f = p.factors[i]
    if (f === null || f === undefined) {
      first.push(0, 0)
      planes.push(0, 0, 0, 0)
      continue
    }
    var at = planeView(view, origin, cam, f)
    var c = firstTile(at.x - p.margin, tile, true)
    var r = firstTile(at.y - p.margin, tile, true)
    first.push(c, r)
    planes.push(at.x - c * tile, at.y - r * tile,
                ((at.x % p.wrapW) + p.wrapW) % p.wrapW, ((at.y % p.wrapH) + p.wrapH) % p.wrapH)
  }
  return { view: view, camera: cam, dolly: dolly(t, p.layered ? DOLLY_AMOUNT : 0, p.phase),
           first: first, base: [view.x - col * tile, view.y - row * tile], planes: planes }
}

// How often to redraw. "full" is every frame the display shows and
// "balanced" 60 a second. "efficient" and "light" follow the motion: often
// enough that the fastest thing on screen moves no more than STEP_PX between
// redraws, which at these speeds is far fewer than 60, and never fewer than
// MIN_FPS. A third of a pixel is well under what an eye resolves at a desk,
// so a slow drift looks the same drawn 30 times a second as 120.
var STEP_PX = 1 / 3
var MIN_FPS = 20
function redrawRate(quality, fastest, refresh) {
  if (quality === "full") return refresh
  var cap = Math.min(60, refresh)
  if (quality !== "efficient" && quality !== "light") return cap
  return Math.min(cap, Math.max(MIN_FPS, (Number(fastest) || 0) / STEP_PX))
}
// Redraw on every nth frame the display shows: the most frames skipped that
// still gives at least `rate` a second, on a steady beat.
function frameSkip(refresh, rate) {
  return Math.max(1, Math.floor(refresh / rate + 0.05))
}
// How much time a redraw moves the view on by, in seconds, from the
// milliseconds since the last one. Redraws land on the display's frames, so
// the true gap is a whole number of them; the clock reads it to the nearest
// millisecond with a couple more of jitter, which would make the steps
// uneven. So a gap within a third of a frame of a whole number counts as
// that many frames. Anything else (a display whose frames don't come at the
// rate it reports) is taken as measured. At most a second, so the view never
// jumps after a suspend or a stall.
function frameTime(ms, refresh) {
  var interval = 1000 / refresh
  var frames = Math.round(ms / interval)
  var even = frames >= 1 && Math.abs(ms - frames * interval) <= 0.35 * interval
  return Math.min(1, Math.max(0, (even ? frames * interval : ms) / 1000))
}
// Which of five bins a gap between redraws falls in, against the gap
// expected: well early, early, on the beat, late, well late.
function pacingBin(ms, expected) {
  var x = ms / expected
  return x < 0.72 ? 0 : x < 0.9 ? 1 : x < 1.11 ? 2 : x < 1.32 ? 3 : 4
}

// How many tile slots cover a screen span at any offset: every tile the span
// can touch, and never more than the level has.
function slotCount(screenSpan, tileSize, levelTiles) {
  return Math.max(1, Math.min(levelTiles, Math.ceil(screenSpan / tileSize) + 1))
}

// Slots wrap around: slot i always shows the tile index that is congruent to
// i among the n tiles starting at the first one in view. Moving one tile on
// reassigns exactly one row or column of slots, the one that just left the
// screen, so the rest keep their decoded tiles.
function slotTile(slot, firstTile, n) {
  return firstTile + (((slot - firstTile) % n) + n) % n
}

// The first tile in view. A wrapping grid has tiles on every side, so the
// index may go below zero (wrapIndex says which tile it shows).
function firstTile(offset, tileSize, wraps) {
  var i = Math.floor(offset / tileSize)
  return wraps ? i : Math.max(0, i)
}

// A stable phase per screen name, so two monitors look at different places.
function phaseFor(name) {
  var h = 0
  var s = String(name || "")
  for (var i = 0; i < s.length; i++) h = (h * 31 + s.charCodeAt(i)) % 100003
  return h / 100003 * 2 * Math.PI
}

// What decides which tiles are in view on each screen: what it shows, the
// image, the zoom (its level), and whether the star layers are in use. Two
// settings with the same key show the same tiles; a change of key reloads
// them. Without a list of screens, the key of the settings every screen shares.
function reloadKey(config, connected) {
  var names = Array.isArray(connected) && connected.length > 0 ? connected : [""]
  return names.map(function(name) {
    var c = screenPlan(config, name, names)
    return [c.show, c.image, c.source, c.zoom > 0 ? Number(c.zoom) : 0.5,
            c.depth === undefined || c.depth > 0 ? 1 : 0, c.quality === "light" ? 1 : 0].join("|")
  }).join("\n")
}

// Which of the connected screens drift: the ones the settings name, or all of
// them when none is named, or when none of the named ones is connected (a
// laptop away from its dock still drifts). Names, in the order connected.
function driftScreens(wanted, connected) {
  var names = Array.isArray(wanted) ? wanted : []
  var here = connected.filter(function(n) { return names.indexOf(n) >= 0 })
  return here.length > 0 ? here : connected.slice()
}

// The still pictures listed in photos/index.json: only entries with a plain
// name and file name are kept, and their text is cut to a sensible length.
// `group` says where a picture comes from, for the picker's headings; `thumb`
// is a small copy for the picker, beside the picture.
function photoList(index) {
  var list = index && Array.isArray(index.photos) ? index.photos : []
  var out = []
  for (var i = 0; i < list.length && out.length < 96; i++) {
    var p = list[i]
    if (!p || typeof p.name !== "string" || typeof p.file !== "string" || !PLAIN_NAME.test(p.name) || !PLAIN_NAME.test(p.file)) continue
    out.push({ name: p.name, file: p.file,
               thumb: typeof p.thumb === "string" && /^[A-Za-z0-9][A-Za-z0-9._-]*(\/[A-Za-z0-9][A-Za-z0-9._-]*)?$/.test(p.thumb) ? p.thumb : "",
               group: typeof p.group === "string" && PLAIN_NAME.test(p.group) ? p.group : "",
               category: typeof p.category === "string" && PLAIN_NAME.test(p.category) ? p.category : "",
               title: (typeof p.title === "string" && p.title ? p.title : p.name).slice(0, 60),
               fit: p.fit === "whole" ? "whole" : "fill",
               credit: typeof p.credit === "string" ? p.credit.slice(0, 400) : "" })
  }
  return out
}

// The picker's categories, in the order its ribbon shows them. "all" holds
// every picture; each of the others holds the pictures categoryOf puts there.
// A new one (a feed, say) is a line here and a rule in categoryOf.
var CATEGORIES = [
  { key: "all", label: "All", about: "Everything" },
  { key: "drift", label: "Drift", about: "Images the view drifts across, and the glow of their colours" },
  { key: "space", label: "Space", about: "Stills from the Roman, Hubble and Webb telescopes" },
  { key: "spaceflight", label: "Spaceflight", about: "Stills of spaceflight, the Earth and the planets" },
  { key: "aerospace", label: "Aerospace", about: "Stills of aircraft" }
]
// Where each group of stills (photos/index.json) belongs.
var GROUP_CATEGORY = { roman: "space", hubble: "space", webb: "space", classic: "spaceflight", aerospace: "aerospace" }

// The category of one of the picker's pictures, by what it is (`kind`:
// "drift", "glow", "photo", "wallpaper"). A still goes by its own `category`
// where its index names one of CATEGORIES, else by its group; a group not
// known here is taken for a space picture, as most of them are, so that it
// shows somewhere besides "All". The usual wallpaper is nobody's: "" keeps it
// to "All".
function categoryOf(kind, group, category) {
  if (kind === "drift" || kind === "glow") return "drift"
  if (kind !== "photo") return ""
  for (var i = 1; i < CATEGORIES.length; i++) if (CATEGORIES[i].key === category) return category
  return Object.prototype.hasOwnProperty.call(GROUP_CATEGORY, group) ? GROUP_CATEGORY[group] : "space"
}

// The ribbon: the categories that hold a picture, each with how many, "All"
// first and always. `entries` carry a `category`.
function categoryList(entries) {
  var list = Array.isArray(entries) ? entries : []
  var out = []
  for (var i = 0; i < CATEGORIES.length; i++) {
    var c = CATEGORIES[i], n = 0
    for (var j = 0; j < list.length; j++) if (c.key === "all" || (list[j] && list[j].category === c.key)) n++
    if (n > 0 || c.key === "all") out.push({ key: c.key, label: c.label, about: c.about, count: n })
  }
  return out
}

// The entries a category shows, in their own order.
function inCategory(entries, key) {
  var list = Array.isArray(entries) ? entries : []
  if (key === "all" || !key) return list
  return list.filter(function(e) { return e && e.category === key })
}

// How far a card sits from the one in the middle, going round the row: `d`
// is its place less the middle's, `n` how many there are. The row has no
// ends: as many cards sit to the left as to the right, give or take one,
// however few there are.
function ringOffset(d, n) {
  if (!(n > 0)) return 0
  var half = Math.floor(n / 2)
  return ((d + half) % n + n) % n - half
}

// The images Omadrift knows by name, from images/index.json beside the
// plugin: only entries with a plain name are kept, their text cut to a
// sensible length. `zoom` is the zoom an image is first shown at, `thumb` a
// small copy for the picker (a file beside the index), `download` what
// fetching its tiles costs, in words.
function imageList(index) {
  var list = index && Array.isArray(index.images) ? index.images : []
  var out = []
  function text(v, most) { return typeof v === "string" ? v.slice(0, most) : "" }
  for (var i = 0; i < list.length && out.length < 32; i++) {
    var p = list[i]
    if (!p || typeof p.name !== "string" || !PLAIN_NAME.test(p.name)) continue
    out.push({ name: p.name, title: text(p.title, 60) || p.name, telescope: text(p.telescope, 60),
               credit: text(p.credit, 400), about: text(p.about, 240), download: text(p.download, 40),
               zoom: p.zoom > 0 && p.zoom <= 1 ? Number(p.zoom) : 0.5,
               thumb: typeof p.thumb === "string" && PLAIN_NAME.test(p.thumb) ? p.thumb : "" })
  }
  return out
}

// ---------- What each screen shows ----------
//
// Every screen shows one of: "drift" (an image, drifting), "photo" (a still
// picture), "glow" (a soft wash of the drift image's colours) or "wallpaper"
// (the usual wallpaper, left alone). The settings say it for all screens at
// once, and "monitors" holds what a screen has of its own:
//   { "show": "drift", "image": "gum31", "zoom": 0.5,
//     "monitors": { "DP-1": { "show": "photo", "photo": "earthrise" } } }
// Earlier settings named the screens that drift ("screens") and what the rest
// show ("elsewhere"); they are still read, and rewritten in the new form the
// first time the menu changes something.
var SHOWS = ["drift", "photo", "glow", "wallpaper"]
// What a single screen may have its own value for.
var SCREEN_KEYS = ["show", "image", "source", "photo", "speed", "zoom", "depth", "blacks", "quality"]
var PLAIN_NAME = /^[A-Za-z0-9][A-Za-z0-9._-]*$/
var DEFAULT_IMAGE = "gum31"

function record(v) { return v && typeof v === "object" && !Array.isArray(v) ? v : {} }

// Settings written in the per-screen form, not the earlier one.
function perScreen(config) {
  var c = record(config)
  return SHOWS.indexOf(c.show) >= 0 || (!!c.monitors && typeof c.monitors === "object" && !Array.isArray(c.monitors))
}

// The image at one level of the settings: a name ("gum31", its tiles in
// Omadrift's own folder) or a path to a .dzi ("source"), the name first.
function imageOf(level) {
  if (typeof level.image === "string" && PLAIN_NAME.test(level.image)) return { image: level.image, source: "" }
  if (typeof level.source === "string" && level.source !== "") return { image: "", source: level.source }
  return null
}

// The settings as one screen sees them: the shared ones, with the screen's
// own laid over, "show" settled, and the image as a name or a path (one of
// them, the other ""). Everything else is as written, for the reader to check.
function screenPlan(config, name, connected) {
  var c = record(config), own = record(record(c.monitors)[name]), plan = {}
  for (var k in c) if (k !== "monitors") plan[k] = c[k]
  for (var i = 0; i < SCREEN_KEYS.length; i++) if (own[SCREEN_KEYS[i]] !== undefined) plan[SCREEN_KEYS[i]] = own[SCREEN_KEYS[i]]
  var picture = imageOf(own) || imageOf(c) || { image: DEFAULT_IMAGE, source: "" }
  plan.image = picture.image
  plan.source = picture.source
  if (SHOWS.indexOf(own.show) >= 0) plan.show = own.show
  else if (perScreen(c)) plan.show = SHOWS.indexOf(c.show) >= 0 ? c.show : "drift"
  else {
    var elsewhere = ["glow", "photo"].indexOf(c.elsewhere) >= 0 ? c.elsewhere : "wallpaper"
    var all = Array.isArray(connected) ? connected : []
    plan.show = all.indexOf(name) < 0 || driftScreens(c.screens, all).indexOf(name) >= 0 ? "drift" : elsewhere
  }
  return plan
}

// Earlier settings in the per-screen form, showing what they showed: every
// connected screen keeps what it has now, and a screen that was named to
// drift but is away drifts when it comes back.
function migrated(config, connected) {
  var c = record(config)
  if (perScreen(c)) return c
  var all = Array.isArray(connected) ? connected : [], next = {}, monitors = {}
  for (var k in c) if (k !== "screens" && k !== "elsewhere") next[k] = c[k]
  next.show = "drift"
  for (var i = 0; i < all.length; i++) {
    var show = screenPlan(c, all[i], all).show
    if (show !== "drift") monitors[all[i]] = { show: show }
  }
  if (Object.keys(monitors).length > 0) next.monitors = monitors
  return next
}

// The settings after a change. With no screen named the change is for every
// screen: it is written for all, and whatever a screen had of its own for
// those settings is dropped. With a screen named, only that screen takes it.
// A value of undefined removes the setting. Choosing an image by name drops a
// path given at the same level, and the other way round.
function withSettings(config, connected, screen, patch) {
  var next = migrated(config, connected), out = {}, monitors = {}
  for (var k in next) if (k !== "monitors") out[k] = next[k]
  var before = record(next.monitors)
  for (var name in before) monitors[name] = Object.assign({}, record(before[name]))
  var keys = Object.keys(patch)
  if (patch.image !== undefined && patch.source === undefined) keys.push("source")
  if (patch.source !== undefined && patch.image === undefined) keys.push("image")
  function put(target, key) {
    if (patch[key] === undefined) delete target[key]
    else target[key] = patch[key]
  }
  for (var i = 0; i < keys.length; i++) {
    var key = keys[i]
    if (screen && SCREEN_KEYS.indexOf(key) >= 0) {
      if (!monitors[screen]) monitors[screen] = {}
      put(monitors[screen], key)
    } else {
      put(out, key)
      if (SCREEN_KEYS.indexOf(key) >= 0) for (var m in monitors) delete monitors[m][key]
    }
  }
  for (var n in monitors) if (Object.keys(monitors[n]).length === 0) delete monitors[n]
  if (Object.keys(monitors).length > 0) out.monitors = monitors
  return out
}

// Whether the connected screens differ in a setting (the menu then says
// "mixed" where it would mark one choice).
function mixed(config, connected, key) {
  var all = Array.isArray(connected) ? connected : []
  for (var i = 1; i < all.length; i++) {
    if (JSON.stringify(screenPlan(config, all[i], all)[key]) !== JSON.stringify(screenPlan(config, all[0], all)[key])) return true
  }
  return false
}

// ---------- One picture across several screens ----------
//
// With "span" on, the screens that follow the shared choice (those with no
// picture of their own under "monitors") show one picture between them. Each
// screen has a rectangle on a shared wall, and shows the part of the picture
// under it:
//   { "span": true, "wall": { "DP-1": { "x": 1452, "y": -30, "scale": 1.18 } } }
// The wall is measured in the logical pixels of a screen at scale 1; a
// screen's rectangle is x, y, and its logical size times its scale. "wall"
// holds only what was arranged by hand; the rest follows wallDefaults.
var WALL_SCALE_MIN = 0.25
var WALL_SCALE_MAX = 4
// Having any of these of its own, a screen shows its own picture.
var OWN_PICTURE = ["show", "image", "source", "photo"]

function finite(v) { return typeof v === "number" && isFinite(v) }
function wallScale(v) { return Math.round(Math.max(WALL_SCALE_MIN, Math.min(WALL_SCALE_MAX, v)) * 10000) / 10000 }
function wallPlace(v) { return Math.round(v * 100) / 100 }
// Screens as { name, x, y, width, height, mm }: the compositor's arrangement
// in logical pixels, and the millimetres one logical pixel measures (0 or
// absent when the screen doesn't say how large it is).
function wallScreens(screens) {
  return (Array.isArray(screens) ? screens : []).filter(function(s) {
    return s && typeof s.name === "string" && s.name !== "" && finite(s.x) && finite(s.y) && s.width > 0 && s.height > 0
  })
}

// The screens one picture spans: with "span" on, the connected ones without a
// picture of their own, in the order connected. Fewer than two is none.
function spanMembers(config, connected) {
  var c = record(config), all = Array.isArray(connected) ? connected : []
  if (c.span !== true) return []
  var monitors = record(migrated(c, all).monitors)
  var members = all.filter(function(name) {
    var own = record(monitors[name])
    for (var i = 0; i < OWN_PICTURE.length; i++) if (own[OWN_PICTURE[i]] !== undefined) return false
    return true
  })
  return members.length > 1 ? members : []
}

// The settings with spanning switched on or off. Switched on, no screen
// keeps a picture of its own, so every screen is one of those sharing the
// picture. Its other settings stay: a speed, zoom, depth or quality of its
// own is passed over while it shares a drifting image (the shared ones hold),
// and is its own again when spanning is switched off.
function withSpan(config, connected, on) {
  var next = migrated(config, connected), out = {}, monitors = {}
  for (var k in next) if (k !== "monitors") out[k] = next[k]
  out.span = on === true
  var before = record(next.monitors)
  for (var name in before) {
    var own = Object.assign({}, record(before[name]))
    if (on === true) OWN_PICTURE.forEach(function(key) { delete own[key] })
    if (Object.keys(own).length > 0) monitors[name] = own
  }
  if (Object.keys(monitors).length > 0) out.monitors = monitors
  return out
}

// Which side of screen p screen q sits against in the compositor's
// arrangement ("left", "right", "above", "below"), or "" when they share no
// edge. Corners that only meet don't count.
function wallSide(p, q) {
  var near = 1.5
  var tall = Math.min(p.y + p.height, q.y + q.height) - Math.max(p.y, q.y)
  var wide = Math.min(p.x + p.width, q.x + q.width) - Math.max(p.x, q.x)
  if (tall > near && Math.abs(q.x - (p.x + p.width)) <= near) return "right"
  if (tall > near && Math.abs(q.x + q.width - p.x) <= near) return "left"
  if (wide > near && Math.abs(q.y - (p.y + p.height)) <= near) return "below"
  if (wide > near && Math.abs(q.y + q.height - p.y) <= near) return "above"
  return ""
}
// Where a neighbour starts along the edge it shares, once both have their
// wall sizes: tops level stay level, bottoms level stay level, centred stays
// centred, and between those in proportion. p0, pLen and q0, qLen are the two
// screens along the edge as the compositor has them; P0, PLen and QLen the
// same on the wall.
function wallAlong(p0, pLen, P0, PLen, q0, qLen, QLen) {
  var slack = pLen - qLen
  if (Math.abs(slack) >= 1) {
    var share = (q0 - p0) / slack
    if (share >= -1 && share <= 2) return P0 + share * (PLen - QLen)
  }
  // The same length, or well off to one side: the centres keep their offset,
  // at the mean of the two scales.
  var offset = (q0 + qLen / 2) - (p0 + pLen / 2)
  return P0 + PLen / 2 + offset * (PLen / pLen + QLen / qLen) / 2 - QLen / 2
}

// Where each screen sits on the wall before anything is arranged by hand:
// { name: { x, y, scale } }. The first screen that says how large it is has
// scale 1 and stays where the compositor has it; every other screen that says
// so is scaled to match it, millimetre for millimetre, and one that doesn't
// has scale 1. Screens that touch in the compositor's arrangement still touch
// (worked outward from the first one); a screen touching none of those keeps
// the compositor's position.
function wallDefaults(screens) {
  var list = wallScreens(screens), out = {}
  if (list.length === 0) return out
  function known(s) { return s.mm > 0 && isFinite(s.mm) }
  var first = list[0]
  for (var i = 0; i < list.length; i++) if (known(list[i])) { first = list[i]; break }
  function scaleOf(s) { return known(first) && known(s) ? wallScale(s.mm / first.mm) : 1 }
  out[first.name] = { x: wallPlace(first.x), y: wallPlace(first.y), scale: 1 }
  var queue = [first]
  while (queue.length > 0) {
    var p = queue.shift(), P = out[p.name]
    var PW = p.width * P.scale, PH = p.height * P.scale
    for (var j = 0; j < list.length; j++) {
      var q = list[j]
      if (out[q.name]) continue
      var side = wallSide(p, q)
      if (side === "") continue
      var scale = scaleOf(q), QW = q.width * scale, QH = q.height * scale, x, y
      if (side === "right" || side === "left") {
        x = side === "right" ? P.x + PW : P.x - QW
        y = wallAlong(p.y, p.height, P.y, PH, q.y, q.height, QH)
      } else {
        y = side === "below" ? P.y + PH : P.y - QH
        x = wallAlong(p.x, p.width, P.x, PW, q.x, q.width, QW)
      }
      out[q.name] = { x: wallPlace(x), y: wallPlace(y), scale: scale }
      queue.push(q)
    }
  }
  for (var k = 0; k < list.length; k++) {
    var s = list[k]
    if (!out[s.name]) out[s.name] = { x: wallPlace(s.x), y: wallPlace(s.y), scale: scaleOf(s) }
  }
  return out
}

// The wall as the settings and the screens make it:
//   members  the screens one picture spans (spanMembers)
//   rects    for every screen { x, y, width, height, scale, member, adjusted }
//   bounds   the box around the members' rectangles, which the picture
//            fills; null without members
// A saved place on the wall, or the default: a number too large to be a
// place (the sums go wrong long before the largest a file can hold) is none.
var WALL_FAR = 1e6
function wallCoord(value, fallback) {
  return finite(value) && Math.abs(value) <= WALL_FAR ? value : fallback
}
function wall(config, screens) {
  var list = wallScreens(screens), defaults = wallDefaults(list), saved = record(record(config).wall)
  var members = spanMembers(config, list.map(function(s) { return s.name }))
  var rects = {}, x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity
  for (var i = 0; i < list.length; i++) {
    var s = list[i], d = defaults[s.name], own = record(saved[s.name])
    var scale = own.scale > 0 && finite(own.scale) ? wallScale(own.scale) : d.scale
    var r = { x: wallCoord(own.x, d.x), y: wallCoord(own.y, d.y),
              width: s.width * scale, height: s.height * scale, scale: scale,
              member: members.indexOf(s.name) >= 0,
              adjusted: wallCoord(own.x, null) !== null || wallCoord(own.y, null) !== null || (own.scale > 0 && finite(own.scale)) }
    rects[s.name] = r
    if (!r.member) continue
    x0 = Math.min(x0, r.x); y0 = Math.min(y0, r.y)
    x1 = Math.max(x1, r.x + r.width); y1 = Math.max(y1, r.y + r.height)
  }
  return { members: members, rects: rects,
           bounds: members.length > 0 ? { x: x0, y: y0, width: x1 - x0, height: y1 - y0 } : null }
}

// The settings with a screen's place on the wall changed: patch holds any of
// x, y and scale, and null takes the screen's entry away. With no screen
// named, patch is a whole layout ({ name: { x, y, scale } }), and null takes
// every entry away: back to wallDefaults.
function withWall(config, name, patch) {
  var out = Object.assign({}, record(config)), walls = {}, before = record(out.wall)
  for (var k in before) walls[k] = Object.assign({}, record(before[k]))
  function put(screen, change) {
    if (change === null || change === undefined) { delete walls[screen]; return }
    var entry = walls[screen] || {}
    if (finite(change.x)) entry.x = wallPlace(change.x)
    if (finite(change.y)) entry.y = wallPlace(change.y)
    if (change.scale > 0 && finite(change.scale)) entry.scale = wallScale(change.scale)
    if (Object.keys(entry).length > 0) walls[screen] = entry
  }
  if (name) put(name, patch)
  else if (patch === null || patch === undefined) walls = {}
  else for (var n in record(patch)) put(n, patch[n])
  if (Object.keys(walls).length > 0) out.wall = walls
  else delete out.wall
  return out
}

// An arrangement as it is saved: a screen left where it sits by default needs
// no entry, so it gets null (which withWall takes as "remove"), and the rest
// keep theirs. layout and defaults are { name: { x, y, scale } }.
function wallAdjusted(layout, defaults) {
  var out = {}, given = record(layout), usual = record(defaults)
  for (var name in given) {
    var a = record(given[name]), d = usual[name]
    var same = !!d && wallPlace(a.x) === wallPlace(d.x) && wallPlace(a.y) === wallPlace(d.y) && wallScale(a.scale) === wallScale(d.scale)
    out[name] = same ? null : { x: a.x, y: a.y, scale: a.scale }
  }
  return out
}

// A screen's rectangle at another scale, its centre where it was: { x, y, scale }.
function wallResized(rect, scale) {
  var next = wallScale(scale)
  return { x: wallPlace(rect.x + rect.width * (1 - next / rect.scale) / 2),
           y: wallPlace(rect.y + rect.height * (1 - next / rect.scale) / 2), scale: next }
}

// Where a dragged screen comes to rest: at (x, y), or, within `reach` of it,
// with an edge against a neighbour's or level with one. rects is the wall's
// (every screen's rectangle), name the screen being moved.
function wallSnap(rects, name, x, y, reach) {
  var me = rects[name], bestX = reach, bestY = reach, outX = x, outY = y
  if (!me) return { x: x, y: y }
  function tryX(v) { if (Math.abs(v - x) < bestX) { bestX = Math.abs(v - x); outX = v } }
  function tryY(v) { if (Math.abs(v - y) < bestY) { bestY = Math.abs(v - y); outY = v } }
  for (var other in rects) {
    if (other === name) continue
    var o = rects[other]
    tryX(o.x + o.width); tryX(o.x - me.width); tryX(o.x); tryX(o.x + o.width - me.width)
    tryY(o.y + o.height); tryY(o.y - me.height); tryY(o.y); tryY(o.y + o.height - me.height)
    tryY(o.y + (o.height - me.height) / 2)
  }
  return { x: wallPlace(outX), y: wallPlace(outY) }
}

// Where a picture pw by ph falls on the wall: filling the bounds and centred,
// its overflow lost, or, shown whole, as large as fits inside them.
function wallPicture(bounds, pw, ph, whole) {
  var s = whole ? Math.min(bounds.width / pw, bounds.height / ph) : Math.max(bounds.width / pw, bounds.height / ph)
  return { x: bounds.x + (bounds.width - pw * s) / 2, y: bounds.y + (bounds.height - ph * s) / 2,
           width: pw * s, height: ph * s }
}
// A rectangle on the wall as one screen sees it, in that screen's logical
// pixels from its top-left corner.
function wallToScreen(rect, r) {
  return { x: (r.x - rect.x) / rect.scale, y: (r.y - rect.y) / rect.scale,
           width: r.width / rect.scale, height: r.height / rect.scale }
}
// The spanned picture as one screen sees it, and the box it fills (the
// bounds): a picture laid over the box to fill it, or whole, is the same thing.
function spanPicture(bounds, rect, pw, ph, whole) { return wallToScreen(rect, wallPicture(bounds, pw, ph, whole)) }
function spanBox(bounds, rect) { return wallToScreen(rect, bounds) }

// ---------- A drifting image across several screens ----------
//
// The screens one picture spans (spanMembers) can share a drifting image
// too: one camera travels over it, and each screen shows the part of its view
// that lies under the screen's rectangle on the wall.
//
// The zoom is the sharpest screen's (the one with the most pixels to a wall
// unit): it draws its level pixel for pixel, as a screen on its own does, and
// that settles how much of the image a wall unit covers. Every other screen
// shows the same: it takes the level at or just finer than it needs and draws
// it a little smaller. (A level up to SPAN_UPSCALE too coarse is drawn that
// much larger instead: a quarter of the tiles, for a softening nobody sees.)
var SPAN_UPSCALE = 1.03

// The plan for a drifting image across the wall's members.
//   image    { info, content, maxZoom }: the .dzi's fields, the part of the
//            image the view may cover, the finest zoom whose tiles are here;
//            and { topRate, reliefRate }, the nearest plane's rate and the
//            relief's where the image has depth layers (else 0); and
//            { depth }, the depth setting, where it is past DEPTH_MOST
//   zoom     the zoom asked for
//   wall     Drift.wall's answer
//   screens  [{ name, dpr, width, height }], sizes in logical pixels
// Returns null unless at least two members are known, else
//   lead            the sharpest screen's name
//   zoom, minZoom, maxZoom   the lead's zoom in use and its limits: no wider
//                   than keeps the whole box on the image
//   level, area     the lead's level, and the content rectangle at it
//   boxW, boxH      the box the members fill, in the lead's level pixels
//   screens[name]   level; unit, its level's pixels to one of the lead's;
//                   scale, screen pixels to one of its level's (1 on the
//                   lead); offX, offY, its corner in the box (lead pixels);
//                   width, height, the screen in its level's pixels;
//                   centreX, centreY, the box's centre from the screen's
//                   corner, and reach, the farthest the screen gets from it
//                   (its level's pixels); zoom, screen pixels to one pixel
//                   of the whole image; span, what frame() takes as p.span;
//                   margin, the room to keep around it with depth in use
//                   (spanMargin, at the strongest depth setting); shape,
//                   which changes when the tiles it keeps in view do (its
//                   level, or how many of them cover it).
function spanDrift(image, zoom, wall, screens) {
  var info = image ? image.info : null
  var deepest = Math.max(DEPTH_MOST, image && image.depth > 0 ? Number(image.depth) : 0)
  if (!info || !wall || !wall.bounds || !Array.isArray(wall.members)) return null
  var named = {}, list = Array.isArray(screens) ? screens : []
  for (var i = 0; i < list.length; i++) if (list[i] && list[i].width > 0 && list[i].height > 0) named[list[i].name] = list[i]
  var dense = {}, lead = "", most = 0, count = 0
  for (var j = 0; j < wall.members.length; j++) {
    var name = wall.members[j], s = named[name], r = wall.rects[name]
    if (!s || !r || !(r.scale > 0)) continue
    dense[name] = (s.dpr > 0 ? s.dpr : 1) / r.scale
    count++
    if (dense[name] > most * (1 + 1e-9)) { most = dense[name]; lead = name }
  }
  if (count < 2) return null
  var top = maxLevel(info.width, info.height)
  var c = image.content
  var sound = !!c && [c.x, c.y, c.width, c.height].every(finite) && c.width > 0 && c.height > 0
  var whole = sound ? c : { width: info.width, height: info.height }
  // The box in the lead's screen pixels, which are its level's pixels.
  var boxW = wall.bounds.width * most, boxH = wall.bounds.height * most
  var fit = Math.min(whole.width / Math.max(1, boxW), whole.height / Math.max(1, boxH))
  var minZoom = fit >= 1 ? Math.max(1 / 16, Math.pow(2, -Math.floor(Math.log(fit) / Math.LN2))) : 1
  var maxZoom = image.maxZoom > 0 ? Math.min(1, Number(image.maxZoom)) : 1
  var asked = Math.min(maxZoom, Math.max(minZoom, zoom > 0 ? Number(zoom) : 0.5))
  var level = levelFor(info, asked)
  // Planes wrap around after the same stretch of sky at every level down to
  // a sixteenth (wrapTiles), so no screen goes coarser than that.
  var floor = Math.min(level, Math.max(0, top - WRAP_LEVELS))
  var out = { lead: lead, zoom: Math.pow(2, level - top), minZoom: minZoom, maxZoom: maxZoom, level: level,
              area: contentAt(info, level, image.content), boxW: boxW, boxH: boxH, screens: {} }
  for (var name2 in dense) {
    var sc = named[name2], rect = wall.rects[name2], dpr = sc.dpr > 0 ? sc.dpr : 1
    var share = dense[name2] / most
    var own = name2 === lead ? level
      : Math.max(floor, Math.min(level, level + Math.ceil(Math.log(share / SPAN_UPSCALE) / Math.LN2 - 1e-9)))
    var unit = Math.pow(2, own - level), scale = share / unit
    var offX = (rect.x - wall.bounds.x) * most, offY = (rect.y - wall.bounds.y) * most
    var w = Math.ceil(sc.width * dpr) / scale, h = Math.ceil(sc.height * dpr) / scale
    var cx = (boxW / 2 - offX) * unit, cy = (boxH / 2 - offY) * unit
    var far = Math.max(Math.abs(cx), Math.abs(w - cx)), down = Math.max(Math.abs(cy), Math.abs(h - cy))
    var reach = Math.sqrt(far * far + down * down)
    var margin = spanMargin(reach, deepest * (Number(image.topRate) || 0), deepest * (Number(image.reliefRate) || 0))
    var tile = info.tileSize, across = Math.ceil(w), upright = Math.ceil(h)
    out.screens[name2] = { level: own, unit: unit, scale: scale, offX: offX, offY: offY, width: w, height: h,
                           centreX: cx, centreY: cy, reach: reach, margin: margin,
                           shape: [own, Math.ceil(across / tile), Math.ceil(upright / tile),
                                   Math.ceil((across + 2 * margin) / tile), Math.ceil((upright + 2 * margin) / tile)].join("."),
                           zoom: scale * Math.pow(2, own - top),
                           // What frame() asks for as p.span, the group's part repeated.
                           span: { area: out.area, boxW: boxW, boxH: boxH, offX: offX, offY: offY, unit: unit } }
  }
  return out
}

// The room a screen keeps around itself for what the relief and the dolly
// bring into view: both grow with the distance from the centre they work
// about, which for a spanned screen is the box's and may be far off. `reach`
// is that distance, maxFactor the nearest plane's factor, relief the relief's.
// Never less than a screen on its own keeps. Up to DEPTH_MOST the plan keeps
// the same room whatever depth is set, so that a change of depth there does
// not change which tiles are in view. Past it (the picker's "Deepest") the
// room is the depth's own: the plan's key then changes with it, and the
// screens keep their picture while the tiles load, as for a change of zoom.
var MARGIN = 64
var DEPTH_MOST = 1.5
function spanMargin(reach, maxFactor, relief) {
  var f = Math.abs(Number(maxFactor) || 0), r = Math.abs(Number(relief) || 0)
  var need = f * DOLLY_AMOUNT * reach + r * (LOOP_PX * 1.3 + (1 + DOLLY_AMOUNT) * reach)
  return Math.max(MARGIN, Math.ceil(need / 16 + 0.5) * 16)
}

// What decides the tiles the spanned screens keep in view: who they are and
// each one's shape. "" for no plan. A change of it reloads their tiles.
function spanKey(plan) {
  if (!plan) return ""
  return Object.keys(plan.screens).sort().map(function(name) { return name + ":" + plan.screens[name].shape }).join(",")
}

// The spanned screens' one clock. Each screen redraws on its own display's
// beat, so the view cannot be something each adds to as it goes: two screens
// counting frames at different rates would creep apart. It is a function of
// the time instead:
//   clock  { t, s, ramp, at, moving }: seconds of motion and distance
//          travelled as they were at the moment `at` (milliseconds), how far
//          the easing has got, and whether the view was to move since then
// clockAdvance brings the clock to `now` (the view easing to a stop or away
// as a screen's own does; a gap of more than a second while moving counts as
// one second), and clockRead says where it is at a moment near `at`.
function clockAdvance(clock, now, speed) {
  var gap = (now - clock.at) / 1000
  if (!(gap > 0)) return clock
  var t = clock.t, s = clock.s, ramp = clock.ramp
  // At rest it stops for good, so however long the gap, the easing ends it.
  var left = Math.min(gap, clock.moving ? 1 : EASE_SECONDS + 0.5)
  while (left > 0 && (clock.moving || ramp > 0)) {
    var dt = Math.min(left, 1 / 30)
    var before = ramp
    ramp = rampToward(ramp, clock.moving, dt)
    // The mean of the speed across the step: exact enough for steps this short.
    var gain = (ease(before) + ease(ramp)) / 2
    t += dt * gain
    s += speed * dt * gain
    left -= dt
  }
  return { t: t, s: s, ramp: ramp, at: now, moving: clock.moving }
}
function clockRead(clock, ms, speed) {
  var dt = (ms - clock.at) / 1000 * ease(clock.ramp)
  return { t: clock.t + dt, s: clock.s + speed * dt }
}
// A screen's own reading of the time, for clockRead. The clock's milliseconds
// jitter by one or two against the display's frames, which would make the
// steps uneven, so a screen counts whole frames (frameTime) and leans gently
// toward the clock: `local` is its last reading, `step` the frames since in
// milliseconds, `now` the clock. Far off (first use, a stall, the screen
// uncovered again), it takes the clock's time as it is.
function clockFollow(local, step, now) {
  var next = local + step
  var off = now - next
  if (!(Math.abs(off) <= 100)) return now
  return next + Math.max(-0.5, Math.min(0.5, off * 0.02))
}

if (typeof module !== "undefined") {
  module.exports = { spanDrift: spanDrift, spanMargin: spanMargin, spanKey: spanKey, MARGIN: MARGIN, DEPTH_MOST: DEPTH_MOST, SPAN_UPSCALE: SPAN_UPSCALE,
                     clockAdvance: clockAdvance, clockRead: clockRead, clockFollow: clockFollow,
                      CATEGORIES: CATEGORIES, GROUP_CATEGORY: GROUP_CATEGORY, categoryOf: categoryOf, categoryList: categoryList, inCategory: inCategory, ringOffset: ringOffset,
                     spanMembers: spanMembers, withSpan: withSpan, wallDefaults: wallDefaults, wall: wall, withWall: withWall, wallAdjusted: wallAdjusted, wallResized: wallResized, wallSnap: wallSnap, wallPicture: wallPicture, spanPicture: spanPicture, spanBox: spanBox, wallSide: wallSide,
                     imageList: imageList, screenPlan: screenPlan, migrated: migrated, withSettings: withSettings, mixed: mixed, perScreen: perScreen, SHOWS: SHOWS, SCREEN_KEYS: SCREEN_KEYS, DEFAULT_IMAGE: DEFAULT_IMAGE,
                     driftScreens: driftScreens, photoList: photoList, reloadKey: reloadKey, parseDzi: parseDzi, maxLevel: maxLevel, levelFor: levelFor, levelSize: levelSize, contentAt: contentAt,
                     axis: axis, axisAt: axisAt, period: period, ROUNDING: ROUNDING, sway: sway, SWAY_PERIOD: SWAY_PERIOD,
                     frame: frame, frameTime: frameTime, redrawRate: redrawRate, frameSkip: frameSkip, pacingBin: pacingBin, STEP_PX: STEP_PX, MIN_FPS: MIN_FPS, ease: ease, rampToward: rampToward, EASE_SECONDS: EASE_SECONDS, dolly: dolly, DOLLY_PERIOD: DOLLY_PERIOD, DOLLY_AMOUNT: DOLLY_AMOUNT, LOOP_PX: LOOP_PX, fastest: fastest,
                     travelOrigin: travelOrigin, planeView: planeView, wrapTiles: wrapTiles, wrapIndex: wrapIndex, WRAP_LEVELS: WRAP_LEVELS,
                     viewAt: viewAt, slotCount: slotCount, slotTile: slotTile,
                     firstTile: firstTile, phaseFor: phaseFor, VERTICAL_STRETCH: VERTICAL_STRETCH }
}
