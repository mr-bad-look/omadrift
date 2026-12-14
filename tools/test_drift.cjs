// node tools/test_drift.cjs
const assert = require("node:assert")
const D = require("../Drift.js")

const dzi = `<?xml version="1.0" encoding="UTF-8"?>
<Image xmlns="http://schemas.microsoft.com/deepzoom/2008"
  Format="jpg"
  Overlap="0"
  TileSize="512"
  >
  <Size
    Height="28406"
    Width="45680"
  />
</Image>`

// Descriptor parsing.
const info = D.parseDzi(dzi)
assert.deepStrictEqual(info, { width: 45680, height: 28406, tileSize: 512, format: "jpg" })
assert.strictEqual(D.parseDzi(dzi.replace('Overlap="0"', 'Overlap="1"')), null, "overlapping tiles are refused")
assert.strictEqual(D.parseDzi(dzi.replace('Format="jpg"', 'Format="../x"')), null, "a format that could leave the folder")
assert.strictEqual(D.parseDzi(""), null)
assert.strictEqual(D.parseDzi("not xml"), null)

// Levels: vips writes 0..16 for this image, 16 being full size.
assert.strictEqual(D.maxLevel(45680, 28406), 16)
assert.strictEqual(D.levelFor(info, 1), 16)
assert.strictEqual(D.levelFor(info, 0.5), 15)
assert.strictEqual(D.levelFor(info, 0.3), 14, "rounds to the nearest level")
assert.strictEqual(D.levelFor(info, 4), 16, "never upscales")
assert.strictEqual(D.levelFor(info, 0), 16, "nonsense falls back to full size")
assert.strictEqual(D.levelFor(info, 1e-9), 0)
// Matches the tile counts vips wrote: 90x56, 45x28, 23x14.
assert.deepStrictEqual(D.levelSize(info, 16), { width: 45680, height: 28406, cols: 90, rows: 56 })
assert.deepStrictEqual(D.levelSize(info, 15), { width: 22840, height: 14203, cols: 45, rows: 28 })
assert.deepStrictEqual(D.levelSize(info, 14), { width: 11420, height: 7102, cols: 23, rows: 14 })

// Content rectangles scale to each level, rounding inwards.
const content = { x: 3232, y: 1792, width: 38304, height: 26240 }
assert.deepStrictEqual(D.contentAt(info, 16, content), { x: 3232, y: 1792, width: 38304, height: 26240 })
assert.deepStrictEqual(D.contentAt(info, 15, content), { x: 1616, y: 896, width: 19152, height: 13120 })
assert.deepStrictEqual(D.contentAt(info, 14, { x: 3, y: 5, width: 100, height: 100 }), { x: 1, y: 2, width: 24, height: 24 })
assert.deepStrictEqual(D.contentAt(info, 16, null), { x: 0, y: 0, width: 45680, height: 28406 })
assert.deepStrictEqual(D.contentAt(info, 16, { x: 0, y: 0, width: 0, height: 5 }), { x: 0, y: 0, width: 45680, height: 28406 })
// A hand-written sidecar missing a number, or with text for one, is ignored whole.
assert.deepStrictEqual(D.contentAt(info, 16, { width: 40000, height: 20000 }), { x: 0, y: 0, width: 45680, height: 28406 })
assert.deepStrictEqual(D.contentAt(info, 16, { x: "100", y: 0, width: 40000, height: 20000 }), { x: 0, y: 0, width: 45680, height: 28406 })
assert.deepStrictEqual(D.contentAt(info, 16, { x: NaN, y: 0, width: 40000, height: 20000 }), { x: 0, y: 0, width: 45680, height: 28406 })
assert.deepStrictEqual(D.contentAt(info, 0, content), { x: 0, y: 0, width: 1, height: 1 }, "too small to hold it: whole level")

// The path stays inside the content and never shows past it.
for (let t = 0; t < 4e5; t += 997) {
  const v = D.viewAt(t * 2, content, 2880, 1920, 1.234)
  assert.ok(v.x >= 3232 && v.x + 2880 <= 3232 + 38304, "x in range at " + t)
  assert.ok(v.y >= 1792 && v.y + 1920 <= 1792 + 26240, "y in range at " + t)
}
// Never faster than `speed` on an axis: sample a second apart around the fastest point.
let fastest = 0
for (let t = 0; t < 2e5; t += 37) {
  const a = D.axis(t, 45680, 2880, 2, 1, 0), b = D.axis(t + 1, 45680, 2880, 2, 1, 0)
  fastest = Math.max(fastest, Math.abs(b - a))
}
assert.ok(fastest <= 2 + 1e-9, "never faster than speed, got " + fastest)
assert.ok(fastest >= 1.99, "and reaches it")
// It glides: a frame later it has moved a fraction of a pixel, not a whole one.
{
  const a = D.axis(1000, 45680, 2880, 2, 1, 0), b = D.axis(1000 + 1 / 32, 45680, 2880, 2, 1, 0)
  assert.ok(b - a > 0 && b - a < 0.07, "moved " + (b - a))
}
// Steady, not a sine: at least 90% of top speed for most of the trip.
{
  const P = D.period(45680 - 2880, 2, 1)
  let fast = 0, n = 0
  for (let t = 0; t < P; t += P / 5000) {
    const v = Math.abs(D.axis(t + 0.5, 45680, 2880, 2, 1, 0) - D.axis(t - 0.5, 45680, 2880, 2, 1, 0))
    if (v >= 1.8) fast++
    n++
  }
  assert.ok(fast / n > 0.85, "fast " + (fast / n))
  // and it turns smoothly: slowing over minutes, not bouncing.
  const v = (t) => Math.abs(D.axis(t + 0.5, 45680, 2880, 2, 1, 0) - D.axis(t - 0.5, 45680, 2880, 2, 1, 0))
  assert.ok(v(P / 4 - 120) > 0.3 && v(P / 4 - 120) < 1.5, "two minutes before the edge " + v(P / 4 - 120))
}
// It reaches both edges over a full trip.
const period = D.period(45680 - 2880, 2, 1)
assert.ok(Math.abs(D.axis(period / 4, 45680, 2880, 2, 1, 0) - (45680 - 2880)) < 1e-6)
assert.ok(Math.abs(D.axis(period * 3 / 4, 45680, 2880, 2, 1, 0)) < 1e-6)
// An image narrower than the screen is centred and still.
assert.strictEqual(D.axis(0, 1000, 2880, 2, 1, 0), -940)
assert.strictEqual(D.axis(12345, 1000, 2880, 2, 1, 0), -940)
assert.strictEqual(D.axis(0, 2880, 2880, 2, 1, 0), 0)

// Pan by distance: the same place however fast it got there, and still at 0.
assert.strictEqual(D.axisAt(5000, 45680, 2880, 1, 0.3), D.axis(2500, 45680, 2880, 2, 1, 0.3))
assert.strictEqual(D.axisAt(5000, 45680, 2880, 1, 0.3), D.axis(625, 45680, 2880, 8, 1, 0.3))

// Redraws: 1/16 px per frame at 2 px/s is 32 a second; faster asks for every frame.

// Depth sway: none when off, bounded by the amplitude, and moving about as fast
// as the drift itself at the deeper settings.
assert.deepStrictEqual(D.sway(123, 0, 1), { x: 0, y: 0 })
{
  let maxOff = 0, maxSpeed = 0
  for (let t = 0; t < 20000; t += 1.7) {
    const a = D.sway(t, 24, 0.4), b = D.sway(t + 1, 24, 0.4)
    maxOff = Math.max(maxOff, Math.abs(a.x), Math.abs(a.y))
    maxSpeed = Math.max(maxSpeed, Math.hypot(b.x - a.x, b.y - a.y))
  }
  assert.ok(maxOff <= 24 && maxOff > 23, "offset " + maxOff)
  // A 60 s loop: the nearest stars move against the nebula at a few px/s.
  assert.ok(maxSpeed > 2 && maxSpeed < 3.2, "sway speed " + maxSpeed)
}
// Dolly: none when flat, the set amount at most, and it changes slowly.
// One call a frame gives what the bindings it replaced gave.
{
  const area = { x: 1616, y: 896, width: 19152, height: 13120 }
  const p = { area, screenW: 2880, screenH: 1920, phase: 0.7, tile: 512, margin: 64, layered: true,
              origin: D.travelOrigin(area, 2880, 1920), factors: [-0.325, 0.097, null, 3.632], wrapW: 23040, wrapH: 16384 }
  for (const [distance, t] of [[0, 0], [12345.6, 777.7], [999999, 31]]) {
    const f = D.frame(distance, t, p)
    const view = D.viewAt(distance, area, 2880, 1920, 0.7)
    const cam = D.sway(t, D.LOOP_PX, 0.7)
    assert.deepStrictEqual(f.view, view)
    assert.deepStrictEqual(f.camera, cam)
    assert.strictEqual(f.dolly, D.dolly(t, D.DOLLY_AMOUNT, 0.7))
    assert.strictEqual(f.first.length, 10)
    assert.strictEqual(f.planes.length, 16)
    assert.strictEqual(f.first[0], D.firstTile(view.x - 64, 512, false))
    assert.strictEqual(f.base[0], view.x - f.first[0] * 512)
    assert.strictEqual(f.base[1], view.y - f.first[1] * 512)
    p.factors.forEach((factor, i) => {
      const got = f.planes.slice(4 * i, 4 * i + 4)
      if (factor === null) return assert.deepStrictEqual(got, [0, 0, 0, 0])
      const at = D.planeView(view, p.origin, cam, factor)
      const col = D.firstTile(at.x - 64, 512, true), row = D.firstTile(at.y - 64, 512, true)
      assert.deepStrictEqual([f.first[2 + 2 * i], f.first[3 + 2 * i]], [col, row])
      assert.deepStrictEqual(got, [at.x - col * 512, at.y - row * 512,
                                   ((at.x % 23040) + 23040) % 23040, ((at.y % 16384) + 16384) % 16384])
      // The screen and its margin fall inside the grid's texture.
      assert.ok(got[0] >= 64 && got[0] < 512 + 64 && got[1] >= 64 && got[1] < 512 + 64, "origin " + got)
      assert.ok(got[2] >= 0 && got[2] < 23040 && got[3] >= 0 && got[3] < 16384)
    })
  }
  // Flat: no loop, no dolly.
  const flat = D.frame(500, 40, Object.assign({}, p, { layered: false, factors: [] }))
  assert.deepStrictEqual(flat.camera, { x: 0, y: 0 })
  assert.strictEqual(flat.dolly, 0)
  assert.deepStrictEqual(flat.planes, [])
}

// How often to redraw.
assert.strictEqual(D.redrawRate("full", 5, 120), 120)
assert.strictEqual(D.redrawRate("balanced", 5, 120), 60)
assert.strictEqual(D.redrawRate("balanced", 5, 50), 50)
assert.strictEqual(D.redrawRate("nonsense", 5, 120), 60)
for (const q of ["efficient", "light"]) {
  assert.strictEqual(D.redrawRate(q, 0, 120), D.MIN_FPS, "never fewer than the floor")
  assert.strictEqual(D.redrawRate(q, 2, 120), D.MIN_FPS)
  assert.ok(Math.abs(D.redrawRate(q, 10, 120) - 30) < 1e-9, "a third of a pixel a redraw")
  assert.strictEqual(D.redrawRate(q, 40, 120), 60, "never more than balanced")
  assert.strictEqual(D.redrawRate(q, 40, 48), 48)
}
// Every nth frame: at least the rate asked for, at any refresh.
for (const refresh of [48, 59.94, 60, 75, 90, 120, 144, 165, 240]) {
  for (const fastest of [0, 2, 7, 9.3, 12, 15, 19, 25, 60]) {
    for (const q of ["full", "balanced", "efficient", "light"]) {
      const rate = D.redrawRate(q, fastest, refresh)
      const n = D.frameSkip(refresh, rate)
      assert.ok(Number.isInteger(n) && n >= 1)
      assert.ok(refresh / n >= rate * 0.95, `${q} at ${refresh} Hz, ${fastest} px/s: ${refresh / n} of ${rate}`)
      // The step between redraws, where the rate is not capped.
      if (rate < Math.min(60, refresh)) assert.ok(fastest / (refresh / n) <= D.STEP_PX * 1.06, "step " + fastest / (refresh / n))
    }
  }
}
assert.strictEqual(D.frameSkip(120, 60), 2)
assert.strictEqual(D.frameSkip(120, 30), 4)
assert.strictEqual(D.frameSkip(120, 28), 4)
assert.strictEqual(D.frameSkip(120, 20), 6)
assert.strictEqual(D.frameSkip(59.94, 60), 1)
assert.strictEqual(D.frameSkip(60, 20), 3)
// A redraw's step in time: whole display frames when the gap is near one.
assert.ok(Math.abs(D.frameTime(16, 120) - 2 / 120) < 1e-12)
assert.ok(Math.abs(D.frameTime(17, 120) - 2 / 120) < 1e-12)
assert.ok(Math.abs(D.frameTime(14, 120) - 2 / 120) < 1e-12, "a jittery clock still counts two frames")
assert.ok(Math.abs(D.frameTime(25, 120) - 3 / 120) < 1e-12, "a missed frame is counted")
assert.ok(Math.abs(D.frameTime(33, 60) - 2 / 60) < 1e-12)
assert.strictEqual(D.frameTime(8, 60), 0.008, "frames faster than the display reports: as measured")
assert.strictEqual(D.frameTime(3, 120), 0.003)
assert.strictEqual(D.frameTime(0, 120), 0)
assert.strictEqual(D.frameTime(5000, 120), 1, "never more than a second")
assert.strictEqual(D.frameTime(-5, 120), 0)
{
  // A minute of 60 fps redraws timed by a millisecond clock adds up to a minute.
  let total = 0, clock = 0
  for (let i = 1; i <= 3600; i++) { const now = Math.round(i * 1000 / 60); total += D.frameTime(now - clock, 120); clock = now }
  assert.ok(Math.abs(total - 60) < 1e-6, "a minute: " + total)
}

// Pacing bins scale with the gap expected.
assert.strictEqual(D.pacingBin(16.7, 16.67), 2)
assert.strictEqual(D.pacingBin(33.3, 33.33), 2)
assert.strictEqual(D.pacingBin(16.7, 33.33), 0)
assert.strictEqual(D.pacingBin(50, 33.33), 4)
assert.strictEqual(D.pacingBin(13, 16.67), 1)
assert.strictEqual(D.pacingBin(20, 16.67), 3)

// Easing to a stop and away: still at rest, full speed at the end, never
// backwards, and the whole ramp takes EASE_SECONDS either way.
assert.strictEqual(D.ease(0), 0)
assert.strictEqual(D.ease(1), 1)
assert.strictEqual(D.ease(-1), 0)
assert.strictEqual(D.ease(2), 1)
assert.strictEqual(D.ease(0.5), 0.5)
{
  let ramp = 0, last = 0, frames = 0, travelled = 0
  while (ramp < 1) {
    ramp = D.rampToward(ramp, true, 1 / 60)
    assert.ok(D.ease(ramp) >= last, "speeds up only")
    last = D.ease(ramp)
    travelled += last / 60
    frames++
  }
  assert.ok(Math.abs(frames / 60 - D.EASE_SECONDS) < 0.05, "ramp up took " + frames / 60)
  assert.ok(Math.abs(travelled - D.EASE_SECONDS / 2) < 0.04, "covers half the distance of full speed: " + travelled)
  frames = 0
  while (ramp > 0) { ramp = D.rampToward(ramp, false, 1 / 60); frames++ }
  assert.ok(Math.abs(frames / 60 - D.EASE_SECONDS) < 0.05, "ramp down took " + frames / 60)
  assert.strictEqual(D.rampToward(0, false, 1), 0)
  assert.strictEqual(D.rampToward(1, true, 1), 1)
}

assert.strictEqual(D.dolly(50, 0, 1), 0)
{
  let top = 0, fastest = 0
  for (let t = 0; t < 2000; t += 0.5) {
    top = Math.max(top, Math.abs(D.dolly(t, D.DOLLY_AMOUNT, 0.3)))
    fastest = Math.max(fastest, Math.abs(D.dolly(t + 1, D.DOLLY_AMOUNT, 0.3) - D.dolly(t, D.DOLLY_AMOUNT, 0.3)))
  }
  assert.ok(top > 0.00199 && top <= 0.002, "dolly " + top)
  // Even the nearest plane (factor 9 at most) moves its corner about 2 px/s.
  assert.ok(fastest * 9 * 1730 < 2.1, "corner moves " + fastest * 9 * 1730 + " px/s")
}

// Travel: at the middle of the view's range every plane is where it was
// photographed; elsewhere a plane slides by its factor times the distance
// from there, so nearer planes move faster and planes behind lag.
{
  const area = { x: 3232, y: 1792, width: 38304, height: 26240 }
  const o = D.travelOrigin(area, 2880, 1920)
  assert.deepStrictEqual(o, { x: 3232 + 17712, y: 1792 + 12160 })
  const still = { x: 0, y: 0 }
  assert.deepStrictEqual(D.planeView(o, o, still, 2), o)
  const v = { x: o.x + 100, y: o.y - 50 }
  assert.deepStrictEqual(D.planeView(v, o, still, 2), { x: v.x + 200, y: v.y - 100 })
  assert.deepStrictEqual(D.planeView(v, o, still, -0.5), { x: v.x - 50, y: v.y + 25 })
  assert.deepStrictEqual(D.planeView(v, o, still, 0), v)
  // The loop is a camera motion too: the plane follows by its factor.
  assert.deepStrictEqual(D.planeView(o, o, { x: 4, y: -2 }, 3), { x: o.x + 12, y: o.y - 6 })
  // So the plane's speed on screen is (1 + factor) times the pan.
  const a = D.viewAt(1000, area, 2880, 1920, 0), b = D.viewAt(1001, area, 2880, 1920, 0)
  const pa = D.planeView(a, o, still, 4), pb = D.planeView(b, o, still, 4)
  assert.ok(Math.abs((pb.x - pa.x) - 5 * (b.x - a.x)) < 1e-6)
}

// Wrapping: a whole number of tiles at every level down to a sixteenth, the
// same distance at each level, and never less than the image.
{
  const info = { width: 45680, height: 28406, tileSize: 512, format: "jpg" }
  const top = D.maxLevel(info.width, info.height)
  for (let down = 0; down <= D.WRAP_LEVELS; down++) {
    const w = D.wrapTiles(info, top - down), size = D.levelSize(info, top - down)
    assert.strictEqual(w.cols * 512 * Math.pow(2, down), 49152, "level -" + down)
    assert.strictEqual(w.rows * 512 * Math.pow(2, down), 32768, "level -" + down)
    assert.ok(w.cols >= size.cols && w.rows >= size.rows)
  }
  assert.strictEqual(D.wrapIndex(-1, 96), 95)
  assert.strictEqual(D.wrapIndex(96, 96), 0)
  assert.strictEqual(D.wrapIndex(5, 96), 5)
}

// Redraws keep up with the fastest layer: the pan alone when flat, the
// nearest plane's (1 + factor) times it with depth, and the loop and dolly
// even when the view holds still.
assert.strictEqual(D.fastest(8, 0, 1730), 8)
assert.ok(Math.abs(D.fastest(8, 4, 0) - (40 + 4 * D.LOOP_PX * 2 * Math.PI / 60 * 1.3)) < 1e-9)
assert.ok(D.fastest(0, 4, 1730) > 2 && D.fastest(0, 4, 1730) < 5, "still: " + D.fastest(0, 4, 1730))

// Slots: enough for any offset, never more than the level has.
assert.strictEqual(D.slotCount(2880, 512, 90), 7)
assert.strictEqual(D.slotCount(1920, 512, 56), 5)
assert.strictEqual(D.slotCount(2880, 512, 3), 3)
assert.strictEqual(D.slotCount(2048, 512, 90), 5, "an exact multiple can still straddle one more")
for (let x = 0; x < 45680 - 2880; x += 61.37) {
  const first = D.firstTile(x, 512), n = D.slotCount(2880, 512, 90)
  const shown = new Set()
  for (let i = 0; i < n; i++) shown.add(D.slotTile(i, first, n))
  const last = Math.floor((x + 2880) / 512)   // a fractional view touches one more pixel
  for (let c = first; c <= last; c++) assert.ok(shown.has(c), "column " + c + " missing at x=" + x)
}
// Moving one tile on reassigns exactly one slot.
{
  const n = 7
  let changed = 0
  for (let i = 0; i < n; i++) if (D.slotTile(i, 10, n) !== D.slotTile(i, 11, n)) changed++
  assert.strictEqual(changed, 1)
}
assert.strictEqual(D.firstTile(-940, 512), 0)
assert.strictEqual(D.firstTile(-940, 512, true), -2, "a wrapping grid goes on to the left")

// Phases differ per screen and stay in range.
assert.notStrictEqual(D.phaseFor("eDP-1"), D.phaseFor("DP-9"))
assert.ok(D.phaseFor("eDP-1") >= 0 && D.phaseFor("eDP-1") < 2 * Math.PI)

// Only a change of image, zoom, or depth on or off reloads the tiles in view.
{
  const base = { source: "~/a.dzi", zoom: 0.5, depth: 1, quality: "balanced", speed: 2, blacks: 0 }
  const same = (patch) => D.reloadKey(Object.assign({}, base, patch)) === D.reloadKey(base)
  assert.ok(same({ speed: 8 }) && same({ blacks: 1 }) && same({ depth: 2.5 }) && same({ quality: "efficient" }))
  assert.ok(same({ behindWindows: true }) && same({ enabled: false }))
  assert.ok(!same({ depth: 0 }) && !same({ zoom: 0.25 }) && !same({ quality: "light" }) && !same({ source: "~/b.dzi" }))
  assert.strictEqual(D.reloadKey({}), D.reloadKey({ zoom: 0.5, depth: 1 }), "defaults count as themselves")
  assert.strictEqual(typeof D.reloadKey(null), "string")
}

// Which screens drift.
{
  const three = ["eDP-1", "DP-1", "DP-2"]
  assert.deepStrictEqual(D.driftScreens(undefined, three), three)
  assert.deepStrictEqual(D.driftScreens([], three), three)
  assert.deepStrictEqual(D.driftScreens(["DP-2", "eDP-1"], three), ["eDP-1", "DP-2"], "in the order connected")
  assert.deepStrictEqual(D.driftScreens(["DP-1"], ["eDP-1"]), ["eDP-1"], "none of the named ones connected: all drift")
  assert.deepStrictEqual(D.driftScreens("DP-1", three), three, "anything but a list counts as all")
  assert.deepStrictEqual(D.driftScreens(["DP-1"], []), [])
}

// The list of still pictures.
{
  const list = D.photoList({ photos: [
    { name: "gum31", file: "gum31.jpg", title: "Gum 31", credit: "NASA" },
    { name: "../etc", file: "x.jpg" }, { name: "a", file: "../../x.jpg" }, { name: "b", file: "sub/x.jpg" },
    { name: "plain", file: "plain.jpg" }, null, "text",
    { name: "long", file: "long.jpg", title: "t".repeat(200), credit: "<img src=x>".repeat(100) } ] })
  assert.deepStrictEqual(list.map(p => p.name), ["gum31", "plain", "long"])
  assert.strictEqual(list[1].title, "plain")
  assert.ok(list[2].title.length === 60 && list[2].credit.length === 400)
  assert.deepStrictEqual(D.photoList(null), [])
  assert.deepStrictEqual(D.photoList({ photos: "no" }), [])
}

// What each screen shows: shared settings, with a screen's own laid over.
{
  const two = ["eDP-1", "DP-1"]
  // Nothing set: every screen drifts across the first image.
  assert.deepStrictEqual(D.screenPlan({}, "eDP-1", two), { image: "gum31", source: "", show: "drift" })
  assert.deepStrictEqual(D.screenPlan(null, "eDP-1", two), { image: "gum31", source: "", show: "drift" })
  // Earlier settings: the named screens drift, the rest show "elsewhere".
  const old = { screens: ["DP-1"], elsewhere: "photo", photo: "orion", source: "~/x.dzi", zoom: 0.25 }
  assert.strictEqual(D.screenPlan(old, "DP-1", two).show, "drift")
  assert.strictEqual(D.screenPlan(old, "eDP-1", two).show, "photo")
  assert.strictEqual(D.screenPlan(old, "eDP-1", two).photo, "orion")
  assert.strictEqual(D.screenPlan(old, "eDP-1", ["eDP-1"]).show, "drift", "away from the named screen, the one left drifts")
  assert.strictEqual(D.screenPlan({ screens: ["DP-1"] }, "eDP-1", two).show, "wallpaper")
  assert.strictEqual(D.screenPlan(old, "DP-1", two).source, "~/x.dzi")
  assert.strictEqual(D.screenPlan(old, "DP-1", two).image, "")
  // The per-screen form.
  const now = { show: "drift", image: "gum31", zoom: 0.5, speed: 2,
                monitors: { "DP-1": { image: "cosmic-cliffs", zoom: 1 }, "HDMI-1": { show: "photo", photo: "earthrise" } } }
  assert.strictEqual(D.screenPlan(now, "eDP-1", two).image, "gum31")
  assert.strictEqual(D.screenPlan(now, "eDP-1", two).zoom, 0.5)
  assert.strictEqual(D.screenPlan(now, "DP-1", two).image, "cosmic-cliffs")
  assert.strictEqual(D.screenPlan(now, "DP-1", two).zoom, 1)
  assert.strictEqual(D.screenPlan(now, "DP-1", two).speed, 2, "what a screen doesn't set, it shares")
  assert.strictEqual(D.screenPlan(now, "HDMI-1", two).show, "photo")
  assert.strictEqual(D.screenPlan(now, "HDMI-1", two).photo, "earthrise")
  assert.strictEqual(D.screenPlan(now, "DP-1", two).monitors, undefined)
  assert.strictEqual(D.screenPlan({ show: "nonsense", monitors: {} }, "DP-1", two).show, "drift")
  assert.strictEqual(D.screenPlan({ show: "glow", monitors: { "DP-1": { show: "sideways" } } }, "DP-1", two).show, "glow")
  // A name beats a path at the same level; a screen's own image beats the shared one.
  assert.deepStrictEqual([D.screenPlan({ image: "a", source: "~/b.dzi" }, "x", ["x"]).image, D.screenPlan({ image: "a", source: "~/b.dzi" }, "x", ["x"]).source], ["a", ""])
  assert.strictEqual(D.screenPlan({ image: "../a", source: "~/b.dzi" }, "x", ["x"]).source, "~/b.dzi", "a name that isn't plain is not used")
  assert.strictEqual(D.screenPlan({ image: "a", monitors: { x: { source: "~/c.dzi" } } }, "x", ["x"]).source, "~/c.dzi")
  assert.strictEqual(D.screenPlan({ image: "a", monitors: { x: { source: "~/c.dzi" } } }, "x", ["x"]).image, "")
  assert.strictEqual(D.screenPlan({ monitors: "no" }, "x", ["x"]).show, "drift")
  assert.strictEqual(D.screenPlan({ monitors: { x: "no" } }, "x", ["x"]).show, "drift")

  // Earlier settings rewritten: each screen keeps what it shows.
  assert.deepStrictEqual(D.migrated(old, two),
    { photo: "orion", source: "~/x.dzi", zoom: 0.25, show: "drift", monitors: { "eDP-1": { show: "photo" } } })
  assert.deepStrictEqual(D.migrated({ speed: 4 }, two), { speed: 4, show: "drift" })
  assert.deepStrictEqual(D.migrated(now, two), now, "already in the new form")
  for (const name of two) assert.strictEqual(D.screenPlan(D.migrated(old, two), name, two).show, D.screenPlan(old, name, two).show)

  // A change for every screen, and for one.
  assert.deepStrictEqual(D.withSettings({}, two, "", { speed: 4 }), { show: "drift", speed: 4 })
  assert.deepStrictEqual(D.withSettings(now, two, "", { zoom: 0.25 }).monitors,
    { "DP-1": { image: "cosmic-cliffs" }, "HDMI-1": { show: "photo", photo: "earthrise" } }, "for all: a screen's own value goes")
  assert.strictEqual(D.withSettings(now, two, "", { zoom: 0.25 }).zoom, 0.25)
  assert.deepStrictEqual(D.withSettings(now, two, "eDP-1", { zoom: 0.25 }).monitors["eDP-1"], { zoom: 0.25 })
  assert.strictEqual(D.withSettings(now, two, "eDP-1", { zoom: 0.25 }).zoom, 0.5, "for one: the shared value stays")
  assert.deepStrictEqual(now.monitors["DP-1"], { image: "cosmic-cliffs", zoom: 1 }, "the settings given are not changed")
  // Settings that are not a screen's go to the shared ones even with a screen named.
  assert.strictEqual(D.withSettings(now, two, "DP-1", { behindWindows: true }).behindWindows, true)
  assert.strictEqual(D.withSettings(now, two, "DP-1", { behindWindows: true }).monitors["DP-1"].behindWindows, undefined)
  // Showing a still on every screen, then a drift on one.
  const stills = D.withSettings(now, two, "", { show: "photo", photo: "orion" })
  assert.deepStrictEqual(stills.monitors, { "DP-1": { image: "cosmic-cliffs", zoom: 1 } })
  assert.strictEqual(D.screenPlan(stills, "HDMI-1", two).photo, "orion")
  const one = D.withSettings(stills, two, "DP-1", { show: "drift", image: "gum31", zoom: 0.5 })
  assert.deepStrictEqual(one.monitors["DP-1"], { image: "gum31", zoom: 0.5, show: "drift" })
  // undefined removes; an emptied screen leaves the list, an emptied list goes.
  assert.strictEqual(D.withSettings({ show: "drift", monitors: { x: { zoom: 1 } } }, ["x"], "x", { zoom: undefined }).monitors, undefined)
  // A name replaces a path at the same level, and a path a name.
  assert.deepStrictEqual(D.withSettings({ source: "~/x.dzi" }, ["x"], "", { image: "gum31" }), { show: "drift", image: "gum31" })
  assert.deepStrictEqual(D.withSettings({ show: "drift", image: "gum31" }, ["x"], "", { source: "~/x.dzi" }), { show: "drift", source: "~/x.dzi" })
  // A change to earlier settings rewrites them first.
  assert.deepStrictEqual(D.withSettings(old, two, "eDP-1", { photo: "lmc" }).monitors, { "eDP-1": { show: "photo", photo: "lmc" } })
  assert.strictEqual(D.withSettings(old, two, "", { speed: 8 }).screens, undefined)

  assert.strictEqual(D.mixed(now, two, "image"), true)
  assert.strictEqual(D.mixed(now, two, "speed"), false)
  assert.strictEqual(D.mixed(now, ["eDP-1"], "image"), false)
  assert.strictEqual(D.mixed(old, two, "show"), true)

  // A screen's own image or zoom reloads its tiles; the key covers every screen.
  assert.notStrictEqual(D.reloadKey(now, two), D.reloadKey(D.withSettings(now, two, "DP-1", { zoom: 0.5 }), two))
  assert.strictEqual(D.reloadKey(now, two), D.reloadKey(D.withSettings(now, two, "DP-1", { speed: 8 }), two))
  assert.notStrictEqual(D.reloadKey(now, two), D.reloadKey(D.withSettings(now, two, "eDP-1", { show: "photo" }), two))
}

// The picker's fields in the stills' index.
{
  const list = D.photoList({ photos: [
    { name: "a", file: "a.jpg", thumb: "thumbs/a.jpg", group: "hubble", title: "A" },
    { name: "b", file: "b.jpg", thumb: "../b.jpg", group: "x y", fit: "whole" } ] })
  assert.deepStrictEqual(list[0], { name: "a", file: "a.jpg", thumb: "thumbs/a.jpg", group: "hubble", category: "", title: "A", fit: "fill", credit: "" })
  assert.deepStrictEqual([list[1].thumb, list[1].group, list[1].fit], ["", "", "whole"], "a thumb that leaves the folder, a group that isn't plain")
}

// The images known by name.
{
  const list = D.imageList({ images: [
    { name: "gum31", title: "Gum 31", telescope: "Roman", credit: "NASA", zoom: 0.5, thumb: "gum31.jpg", download: "410 MB" },
    { name: "../x", title: "no" }, { name: "b", zoom: 7, thumb: "../b.jpg" }, "junk" ] })
  assert.strictEqual(list.length, 2)
  assert.deepStrictEqual(list[0], { name: "gum31", title: "Gum 31", telescope: "Roman", credit: "NASA", about: "", download: "410 MB", zoom: 0.5, thumb: "gum31.jpg" })
  assert.deepStrictEqual([list[1].title, list[1].zoom, list[1].thumb], ["b", 0.5, ""])
  assert.deepStrictEqual(D.imageList(null), [])
}

// One picture across several screens.
{
  const near = (a, b, why) => assert.ok(Math.abs(a - b) < 1e-6, `${why || ""}: ${a} vs ${b}`)
  const two = ["eDP-1", "DP-1"]
  // Who is in: every screen without a picture of its own, and never just one.
  assert.deepStrictEqual(D.spanMembers({ show: "photo", photo: "a" }, two), [], "span is off unless asked for")
  assert.deepStrictEqual(D.spanMembers({ span: true, show: "photo", photo: "a" }, two), two)
  assert.deepStrictEqual(D.spanMembers({ span: true, monitors: { "DP-1": { speed: 4, zoom: 1 } } }, two), two, "a speed of its own is not a picture of its own")
  assert.deepStrictEqual(D.spanMembers({ span: true, monitors: { "DP-1": { photo: "b" } } }, two), [], "one left is none")
  assert.deepStrictEqual(D.spanMembers({ span: true, monitors: { "DP-1": { show: "glow" } } }, ["eDP-1", "DP-1", "DP-2"]), ["eDP-1", "DP-2"])
  // Switched on from the picker, every screen shares the picture: none keeps
  // a picture of its own. The rest of what a screen has of its own stays.
  {
    const mixed = { show: "drift", image: "gum31", zoom: 0.5, wall: { "DP-1": { x: 5 } },
                    monitors: { "DP-1": { show: "photo", photo: "b", zoom: 1, blacks: 0.6 }, "DP-2": { image: "cosmic-cliffs", source: "/x.dzi", speed: 4, depth: 0, quality: "full" } } }
    const on = D.withSpan(mixed, two, true)
    assert.deepStrictEqual(on, { show: "drift", image: "gum31", zoom: 0.5, wall: { "DP-1": { x: 5 } }, span: true,
                                 monitors: { "DP-1": { zoom: 1, blacks: 0.6 }, "DP-2": { speed: 4, depth: 0, quality: "full" } } })
    assert.deepStrictEqual(D.spanMembers(on, two), two)
    assert.deepStrictEqual(D.spanMembers(on, ["eDP-1", "DP-1", "DP-2"]), ["eDP-1", "DP-1", "DP-2"], "one that is away joins when it is back")
    assert.strictEqual(mixed.monitors["DP-1"].photo, "b", "the settings given are left as they were")
    const off = D.withSpan(Object.assign({}, mixed, { span: true }), two, false)
    assert.strictEqual(off.span, false)
    assert.deepStrictEqual(off.monitors, mixed.monitors, "switched off, the screens keep what they have")
    assert.deepStrictEqual(D.withSpan({ show: "photo", photo: "a" }, two, true), { show: "photo", photo: "a", span: true })
    // Settings in the earlier form come out in the per-screen one, as with any change.
    assert.deepStrictEqual(D.withSpan({ screens: ["eDP-1"], elsewhere: "glow" }, two, true), { show: "drift", span: true })
    // Written by hand, a screen's own picture with span on still leaves it out.
    assert.deepStrictEqual(D.spanMembers({ span: true, monitors: { "DP-1": { photo: "b" } } }, ["eDP-1", "DP-1", "DP-2"]), ["eDP-1", "DP-2"])
  }
  assert.deepStrictEqual(D.spanMembers({ span: true }, ["eDP-1"]), [])
  assert.deepStrictEqual(D.spanMembers({ span: true, screens: ["DP-1"], elsewhere: "photo" }, two), [], "earlier settings: the screen left to a still has a picture of its own")
  assert.deepStrictEqual(D.spanMembers({ span: true, screens: ["DP-1"] }, two), [], "earlier settings: the other screen was left to the wallpaper")
  assert.deepStrictEqual(D.spanMembers(null, two), [])

  // Defaults: nothing known about sizes, the compositor's arrangement as it is.
  const laptop = { name: "eDP-1", x: 0, y: 0, width: 1440, height: 960 }
  const desk = { name: "DP-1", x: 1440, y: 0, width: 1920, height: 1080 }
  assert.deepStrictEqual(D.wallDefaults([laptop, desk]), { "eDP-1": { x: 0, y: 0, scale: 1 }, "DP-1": { x: 1440, y: 0, scale: 1 } })
  assert.deepStrictEqual(D.wallDefaults([]), {})
  assert.deepStrictEqual(D.wallDefaults(null), {})
  assert.deepStrictEqual(D.wallDefaults([laptop, { name: "", x: 0, y: 0, width: 5, height: 5 }, { name: "bad", x: 0, y: 0, width: 0, height: 5 }]), { "eDP-1": { x: 0, y: 0, scale: 1 } })

  // Sizes known: the first is the measure, the other is scaled to it and
  // still touches. 0.2 mm a pixel against 0.25: a quarter larger.
  {
    const d = D.wallDefaults([Object.assign({ mm: 0.2 }, laptop), Object.assign({ mm: 0.25 }, desk)])
    assert.deepStrictEqual(d["eDP-1"], { x: 0, y: 0, scale: 1 })
    assert.deepStrictEqual(d["DP-1"], { x: 1440, y: 0, scale: 1.25 }, "tops level stay level")
  }
  // Bottoms level stay level; centred stays centred; between, in proportion.
  {
    const at = y => D.wallDefaults([Object.assign({ mm: 0.2 }, laptop), Object.assign({ mm: 0.25 }, desk, { y })])["DP-1"]
    assert.deepStrictEqual(at(-120), { x: 1440, y: 960 - 1350, scale: 1.25 }, "bottoms level")
    assert.deepStrictEqual(at(-60), { x: 1440, y: (960 - 1350) / 2, scale: 1.25 }, "centred")
    near(at(-30).y, (960 - 1350) / 4, "a quarter of the way")
  }
  // To the left and above; and the same size on the shared edge keeps the centres' offset.
  {
    const left = D.wallDefaults([Object.assign({ mm: 0.2 }, laptop), { name: "DP-2", x: -1920, y: 0, width: 1920, height: 1080, mm: 0.1 }])["DP-2"]
    assert.deepStrictEqual(left, { x: -960, y: 0, scale: 0.5 })
    const above = D.wallDefaults([laptop, { name: "DP-3", x: 0, y: -960, width: 1440, height: 960 }])["DP-3"]
    assert.deepStrictEqual(above, { x: 0, y: -960, scale: 1 })
    const beside = D.wallDefaults([Object.assign({ mm: 0.2 }, laptop), { name: "DP-4", x: 1440, y: 100, width: 1280, height: 960, mm: 0.4 }])["DP-4"]
    assert.deepStrictEqual(beside, { x: 1440, y: 480 + 100 * 1.5 - 960, scale: 2 })
  }
  // A screen that doesn't say its size has scale 1, whatever the others say;
  // the measure is the first that does. One touching nothing stays put.
  {
    const d = D.wallDefaults([laptop, Object.assign({ mm: 0.25 }, desk), { name: "far", x: 9000, y: 50, width: 800, height: 600, mm: 0.5 }])
    assert.deepStrictEqual(d["DP-1"], { x: 1440, y: 0, scale: 1 }, "the measure")
    assert.deepStrictEqual(d["eDP-1"], { x: 0, y: 0, scale: 1 })
    assert.deepStrictEqual(d["far"], { x: 9000, y: 50, scale: 2 })
    assert.strictEqual(D.wallDefaults([Object.assign({ mm: 0.01 }, laptop), Object.assign({ mm: 1 }, desk)])["DP-1"].scale, 4, "never past the limits")
  }
  // A chain: the third touches only the second.
  {
    const d = D.wallDefaults([Object.assign({ mm: 0.2 }, laptop), Object.assign({ mm: 0.25 }, desk), { name: "DP-5", x: 3360, y: 0, width: 1000, height: 1080, mm: 0.25 }])
    assert.deepStrictEqual(d["DP-5"], { x: 1440 + 1920 * 1.25, y: 0, scale: 1.25 })
  }
  assert.strictEqual(D.wallSide(laptop, { name: "c", x: 1440, y: 960, width: 10, height: 10 }), "", "corners that only meet")

  // The wall: defaults, with what was arranged by hand laid over.
  {
    const config = { span: true, show: "photo", photo: "a", wall: { "DP-1": { x: 1500, scale: 1.1 }, gone: { x: 1 }, "eDP-1": { scale: "big", y: null } } }
    const w = D.wall(config, [laptop, desk])
    assert.deepStrictEqual(w.members, two)
    assert.deepStrictEqual(w.rects["eDP-1"], { x: 0, y: 0, width: 1440, height: 960, scale: 1, member: true, adjusted: false })
    near(w.rects["DP-1"].width, 2112); near(w.rects["DP-1"].height, 1188)
    assert.deepStrictEqual([w.rects["DP-1"].x, w.rects["DP-1"].y, w.rects["DP-1"].scale, w.rects["DP-1"].adjusted], [1500, 0, 1.1, true])
    near(w.bounds.x, 0); near(w.bounds.y, 0); near(w.bounds.width, 3612); near(w.bounds.height, 1188)
    const alone = D.wall({ span: true, monitors: { "DP-1": { show: "drift" } } }, [laptop, desk])
    assert.deepStrictEqual([alone.members, alone.bounds, alone.rects["DP-1"].member], [[], null, false])
    assert.strictEqual(D.wall({ wall: { "DP-1": { scale: 99 } } }, [laptop, desk]).rects["DP-1"].scale, 4)
    // Only the members make the bounds.
    const three = D.wall({ span: true, monitors: { "DP-1": { photo: "b" } } }, [laptop, desk, { name: "DP-2", x: 3360, y: 0, width: 1000, height: 500 }])
    assert.deepStrictEqual(three.members, ["eDP-1", "DP-2"])
    assert.deepStrictEqual(three.bounds, { x: 0, y: 0, width: 4360, height: 960 })
  }

  // Changing it.
  {
    const a = D.withWall({ span: true }, "DP-1", { x: 10.004, y: -3.337, scale: 1.23456 })
    assert.deepStrictEqual(a, { span: true, wall: { "DP-1": { x: 10, y: -3.34, scale: 1.2346 } } })
    assert.deepStrictEqual(D.withWall(a, "DP-1", { scale: 9 }).wall["DP-1"], { x: 10, y: -3.34, scale: 4 })
    assert.deepStrictEqual(D.withWall(a, "DP-1", null), { span: true })
    const b = D.withWall(a, "", { "eDP-1": { x: 0, y: 0, scale: 1 }, "DP-1": { x: 20 } })
    assert.deepStrictEqual(b.wall, { "DP-1": { x: 20, y: -3.34, scale: 1.2346 }, "eDP-1": { x: 0, y: 0, scale: 1 } })
    assert.deepStrictEqual(D.withWall(b, "", null), { span: true })
    assert.deepStrictEqual(a.wall["DP-1"].x, 10, "the settings given are left as they were")
    assert.deepStrictEqual(D.withWall({ span: true }, "DP-1", { x: "left" }), { span: true })
  }

  // Saved, only the screens moved from where they sit by default keep an entry.
  {
    const usual = D.wallDefaults([{ name: "DP-1", x: 0, y: 0, width: 1440, height: 960 }, { name: "DP-2", x: 1440, y: 0, width: 1920, height: 1080 }])
    const tried = { "DP-1": { x: 0, y: 0, scale: 1 }, "DP-2": { x: 1500, y: -40, scale: 0.9 } }
    assert.deepStrictEqual(D.wallAdjusted(tried, usual), { "DP-1": null, "DP-2": { x: 1500, y: -40, scale: 0.9 } })
    const saved = D.withWall({ span: true, wall: { "DP-1": { x: 5, y: 5, scale: 1 }, "DP-9": { x: 9, y: 9, scale: 1 } } }, "", D.wallAdjusted(tried, usual))
    assert.deepStrictEqual(saved.wall, { "DP-9": { x: 9, y: 9, scale: 1 }, "DP-2": { x: 1500, y: -40, scale: 0.9 } }, "a screen not here now keeps its entry")
    assert.deepStrictEqual(D.withWall({ span: true, wall: { "DP-2": { x: 1, y: 1, scale: 1 } } }, "", D.wallAdjusted(usual, usual)), { span: true }, "all as usual: no wall kept")
    assert.deepStrictEqual(D.wallAdjusted({ "DP-3": { x: 1, y: 2, scale: 1 } }, usual), { "DP-3": { x: 1, y: 2, scale: 1 } }, "a screen with no usual place keeps what it was given")
  }

  // A resize keeps the centre; a drag comes to rest against a neighbour.
  {
    const r = { x: 100, y: 50, width: 1000, height: 500, scale: 1 }
    assert.deepStrictEqual(D.wallResized(r, 1.2), { x: 0, y: 0, scale: 1.2 })
    assert.deepStrictEqual(D.wallResized(r, 0.01), { x: 475, y: 237.5, scale: 0.25 })
    const rects = { a: { x: 0, y: 0, width: 1440, height: 960 }, b: { x: 2000, y: 300, width: 1920, height: 1080 } }
    assert.deepStrictEqual(D.wallSnap(rects, "b", 1447, 6, 10), { x: 1440, y: 0 }, "against its right edge, tops level")
    assert.deepStrictEqual(D.wallSnap(rects, "b", 1447, -113, 10), { x: 1440, y: -120 }, "bottoms level")
    assert.deepStrictEqual(D.wallSnap(rects, "b", 1447, -55, 10), { x: 1440, y: -60 }, "centred")
    assert.deepStrictEqual(D.wallSnap(rects, "b", 1500, 40, 10), { x: 1500, y: 40 }, "out of reach it stays")
    assert.deepStrictEqual(D.wallSnap(rects, "b", -1915, 3, 10), { x: -1920, y: 0 }, "against its left edge")
    assert.deepStrictEqual(D.wallSnap(rects, "b", 1447, 6, 0), { x: 1447, y: 6 }, "no reach, no snap")
  }

  // The picture: over the members' bounds, and each screen's share of it.
  {
    const w = D.wall({ span: true, wall: { "DP-1": { x: 1440, y: -100, scale: 1.25 } } }, [laptop, desk])
    const b = w.bounds                                   // 0,-100 3840 x 1350
    assert.deepStrictEqual(b, { x: 0, y: -100, width: 3840, height: 1350 })
    const p = D.wallPicture(b, 3840, 2400, false)         // filled: as wide as the bounds, taller
    assert.deepStrictEqual(p, { x: 0, y: -100 + (1350 - 2400) / 2, width: 3840, height: 2400 })
    const whole = D.wallPicture(b, 2400, 2400, true)      // whole: as tall as the bounds, centred
    assert.deepStrictEqual(whole, { x: (3840 - 1350) / 2, y: -100, width: 1350, height: 1350 })
    const onLaptop = D.spanPicture(b, w.rects["eDP-1"], 3840, 2400, false)
    assert.deepStrictEqual(onLaptop, { x: 0, y: -625, width: 3840, height: 2400 })
    const onDesk = D.spanPicture(b, w.rects["DP-1"], 3840, 2400, false)
    assert.deepStrictEqual(onDesk, { x: -1152, y: -420, width: 3072, height: 1920 })
    // The same point of the picture on both sides of the seam: the laptop's
    // right edge at wall y 400 is the desk screen's left edge there.
    const share = (r, x, y) => [(x - r.x) / r.width, (y - r.y) / r.height]
    const left = share(onLaptop, 1440, 400), right = share(onDesk, 0, (400 + 100) / 1.25)
    near(left[0], right[0], "seam x"); near(left[1], right[1], "seam y")
    // The box the picture fills, as a screen sees it: laying the picture
    // over it to fill it gives the same rectangle.
    const box = D.spanBox(b, w.rects["DP-1"])
    assert.deepStrictEqual(box, { x: -1152, y: 0, width: 3072, height: 1080 })
    const s = Math.max(box.width / 3840, box.height / 2400)
    near(box.x + (box.width - 3840 * s) / 2, onDesk.x); near(box.y + (box.height - 2400 * s) / 2, onDesk.y)
    near(3840 * s, onDesk.width)
  }
}

// The picker's categories.
{
  assert.strictEqual(D.categoryOf("drift", "", ""), "drift")
  assert.strictEqual(D.categoryOf("glow", "", ""), "drift")
  assert.strictEqual(D.categoryOf("wallpaper", "", ""), "")
  assert.strictEqual(D.categoryOf("photo", "roman", ""), "space")
  assert.strictEqual(D.categoryOf("photo", "hubble", ""), "space")
  assert.strictEqual(D.categoryOf("photo", "webb", ""), "space")
  assert.strictEqual(D.categoryOf("photo", "classic", ""), "spaceflight")
  assert.strictEqual(D.categoryOf("photo", "aerospace", ""), "aerospace")
  // A group nobody has heard of still shows somewhere besides "All".
  assert.strictEqual(D.categoryOf("photo", "balloons", ""), "space")
  assert.strictEqual(D.categoryOf("photo", "", ""), "space")
  // A still's own category wins where it is one of the ribbon's, and only then.
  assert.strictEqual(D.categoryOf("photo", "roman", "aerospace"), "aerospace")
  assert.strictEqual(D.categoryOf("photo", "classic", "nonsense"), "spaceflight")
  assert.strictEqual(D.categoryOf("photo", "classic", "all"), "spaceflight")
  assert.strictEqual(D.categoryOf("photo", "__proto__", ""), "space")
  assert.strictEqual(D.categoryOf("photo", "constructor", ""), "space")
  assert.strictEqual(D.categoryOf("photo", "roman", "constructor"), "space")

  // Every group the stills come in has a category on the ribbon.
  const keys = D.CATEGORIES.map(c => c.key)
  assert.strictEqual(keys[0], "all")
  assert.strictEqual(new Set(keys).size, keys.length)
  for (const group of Object.keys(D.GROUP_CATEGORY)) assert.ok(keys.indexOf(D.GROUP_CATEGORY[group]) > 0, group)
  const sources = JSON.parse(require("node:fs").readFileSync(require("node:path").join(__dirname, "..", "photos", "sources.json"), "utf8")).photos
  for (const p of sources) assert.ok(D.GROUP_CATEGORY[p.group], p.name + ": group " + p.group + " has no category")

  const entries = [
    { key: "drift:a", category: "drift" }, { key: "drift:b", category: "drift" },
    { key: "photo:x", category: "space" }, { key: "photo:y", category: "aerospace" }, { key: "photo:z", category: "space" },
    { key: "glow", category: "drift" }, { key: "wallpaper", category: "" } ]
  assert.deepStrictEqual(D.categoryList(entries).map(c => [c.key, c.count]),
    [["all", 7], ["drift", 3], ["space", 2], ["aerospace", 1]])
  assert.deepStrictEqual(D.categoryList([]).map(c => [c.key, c.count]), [["all", 0]])
  assert.deepStrictEqual(D.categoryList(null).map(c => c.key), ["all"])
  assert.strictEqual(D.inCategory(entries, "all").length, 7)
  assert.deepStrictEqual(D.inCategory(entries, "drift").map(e => e.key), ["drift:a", "drift:b", "glow"])
  assert.deepStrictEqual(D.inCategory(entries, "space").map(e => e.key), ["photo:x", "photo:z"])
  assert.deepStrictEqual(D.inCategory(entries, "spaceflight"), [])

  // A still's category is read from the index only when it is a plain word.
  const listed = D.photoList({ photos: [
    { name: "a", file: "a.jpg", group: "roman" },
    { name: "b", file: "b.jpg", group: "roman", category: "aerospace" },
    { name: "c", file: "c.jpg", group: "roman", category: "<b>" } ] })
  assert.deepStrictEqual(listed.map(p => p.category), ["", "aerospace", ""])
}

// Cards go round the row: each has one place, as many to the left of the
// middle as to the right, give or take one, however few there are.
{
  for (const n of [1, 2, 3, 4, 5, 9, 12, 50]) {
    for (let at = 0; at < n; at++) {
      const offsets = []
      for (let i = 0; i < n; i++) offsets.push(D.ringOffset(i - at, n))
      assert.strictEqual(offsets[at], 0)
      assert.strictEqual(new Set(offsets).size, n, "one place each, n " + n)
      assert.strictEqual(Math.min(...offsets) + Math.floor(n / 2), 0)
      assert.strictEqual(Math.max(...offsets), n - 1 - Math.floor(n / 2))
      // The next one along is the first on the right, the one before the first on the left.
      if (n > 2) {
        assert.strictEqual(offsets[(at + 1) % n], 1)
        assert.strictEqual(offsets[(at + n - 1) % n], -1)
      }
    }
  }
  assert.deepStrictEqual([0, 1].map(i => D.ringOffset(i - 0, 2)), [0, -1])
  assert.deepStrictEqual([0, 1, 2].map(i => D.ringOffset(i - 2, 3)), [1, -1, 0])
  assert.strictEqual(D.ringOffset(0, 0), 0)
}

// A drifting image across several screens.
{
  const close = (a, b, what, eps = 1e-6) => assert.ok(Math.abs(a - b) <= eps, `${what || ""}: ${a} vs ${b}`)
  const image = { info, content: { x: 64, y: 64, width: 45552, height: 28278 }, maxZoom: 1 }
  // A dense laptop panel (two pixels to a wall unit) and a desk screen of one.
  const screens = [{ name: "a", dpr: 2, x: 0, y: 0, width: 1440, height: 960 },
                   { name: "b", dpr: 1, x: 1440, y: 0, width: 1920, height: 1080 }]
  const flat = [{ name: "a", x: 0, y: 0, width: 1440, height: 960 }, { name: "b", x: 1440, y: 0, width: 1920, height: 1080 }]
  const planFor = (config, zoom) => D.spanDrift(image, zoom, D.wall(Object.assign({ span: true }, config), flat), screens)

  assert.strictEqual(D.spanDrift(image, 0.5, D.wall({}, flat), screens), null, "no span, no plan")
  assert.strictEqual(D.spanDrift({ info: null }, 0.5, D.wall({ span: true }, flat), screens), null, "no image, no plan")

  // The default arrangement: the laptop leads at the level its zoom names,
  // and the desk screen, half as dense, is pixel for pixel one level down.
  {
    const plan = planFor({}, 0.5)
    assert.strictEqual(plan.lead, "a")
    assert.strictEqual(plan.level, 15)
    assert.strictEqual(plan.zoom, 0.5)
    assert.deepStrictEqual([plan.boxW, plan.boxH], [3360 * 2, 1080 * 2], "the box in the lead's pixels")
    const a = plan.screens.a, b = plan.screens.b
    assert.deepStrictEqual([a.level, a.unit, a.scale, a.width, a.height], [15, 1, 1, 2880, 1920])
    assert.deepStrictEqual([b.level, b.unit, b.scale, b.width, b.height], [14, 0.5, 1, 1920, 1080])
    assert.deepStrictEqual([a.offX, a.offY, b.offX, b.offY], [0, 0, 2880, 0])
    assert.deepStrictEqual(b.span, { area: plan.area, boxW: plan.boxW, boxH: plan.boxH, offX: 2880, offY: 0, unit: 0.5 })
    assert.strictEqual(a.zoom, 0.5); assert.strictEqual(b.zoom, 0.25)
    // The box's centre, from each screen's corner, in its own pixels.
    assert.deepStrictEqual([a.centreX, a.centreY], [3360, 1080])
    assert.deepStrictEqual([b.centreX, b.centreY], [(3360 - 2880) / 2, 540])
    close(a.reach, Math.hypot(3360, 1080), "the laptop's far corner")
    close(b.reach, Math.hypot(1920 - 240, 540), "the desk screen's far corner")
  }

  // Resized on the wall, a screen needs a level between two: it takes the
  // finer and draws it smaller. Enlarged, it is less dense still.
  {
    const small = planFor({ wall: { b: { scale: 0.8 } } }, 0.5).screens.b    // 1.25 pixels a unit: 0.625 of the lead
    assert.deepStrictEqual([small.level, small.unit], [15, 1])
    close(small.scale, 0.625, "drawn at"); close(small.width, 1920 / 0.625, "its level pixels across")
    close(small.zoom, 0.5 * 0.625, "its zoom")
    const large = planFor({ wall: { b: { scale: 1.25 } } }, 0.5).screens.b   // 0.8 a unit: 0.4 of the lead
    assert.deepStrictEqual([large.level, large.unit], [14, 0.5])
    close(large.scale, 0.8, "drawn at"); close(large.width, 2400, "its level pixels across")
    // Whatever the scale, a screen's width in the lead's pixels is its
    // width on the wall times the lead's density.
    for (const scale of [0.5, 0.63, 0.8, 0.97, 1, 1.25, 1.7, 2.6]) {
      const plan = planFor({ wall: { b: { scale } } }, 0.5), b = plan.screens.b
      const dense = Math.max(2, 1 / scale)
      close(b.width / b.unit, 1920 * scale * dense, `scale ${scale} width`, 1e-6)
      assert.ok(b.scale > 0.5 && b.scale <= D.SPAN_UPSCALE + 1e-9 || plan.lead === "b", `scale ${scale} draws at ${b.scale}`)
    }
    // A level a hair too coarse is drawn that much larger, not four times the tiles smaller.
    const hair = planFor({ wall: { b: { scale: 0.99 } } }, 0.5).screens.b    // 0.505 of the lead
    assert.strictEqual(hair.level, 14); close(hair.scale, 1 / 0.99, "a hair larger")
    // Shrunk far enough, the desk screen is the sharpest and leads.
    const lead = planFor({ wall: { b: { scale: 0.4 } } }, 0.5)
    assert.strictEqual(lead.lead, "b"); assert.strictEqual(lead.screens.b.scale, 1)
    close(lead.screens.a.scale, 0.8, "the laptop drawn smaller")
  }

  // The zoom: no wider than keeps the box on the image, no finer than the
  // tiles that are here, and no screen coarser than a sixteenth.
  {
    assert.strictEqual(planFor({}, 0.125).minZoom, 0.25, "6720 px of box need a quarter of 45552")
    assert.strictEqual(planFor({}, 0.125).level, 14)
    assert.strictEqual(planFor({}, 0.125).screens.b.level, 13)
    assert.strictEqual(D.spanDrift(Object.assign({}, image, { maxZoom: 0.5 }), 1, D.wall({ span: true }, flat), screens).level, 15)
    const tiny = D.spanDrift({ info, content: null, maxZoom: 1 }, 1 / 16,
      D.wall({ span: true }, [{ name: "a", x: 0, y: 0, width: 300, height: 200 }, { name: "b", x: 300, y: 0, width: 300, height: 200 }]),
      [{ name: "a", dpr: 2, width: 300, height: 200 }, { name: "b", dpr: 1, width: 300, height: 200 }])
    assert.strictEqual(tiny.level, 12); assert.strictEqual(tiny.screens.b.level, 12, "held at a sixteenth")
    close(tiny.screens.b.scale, 0.5, "and drawn at half")
  }

  // The frame: the same point of the image on both sides of a seam, and the
  // same slide of every plane, whatever each screen's level.
  {
    const frameOf = (plan, name, distance, t) => {
      const s = plan.screens[name], tile = 512, wrap = D.wrapTiles(info, s.level)
      return D.frame(distance, t, { phase: 1.1, tile, margin: 64, layered: true, factors: [0.5, -0.3, 4, null],
        wrapW: wrap.cols * tile, wrapH: wrap.rows * tile, screenW: s.width, screenH: s.height, span: s.span })
    }
    for (const config of [{}, { wall: { b: { x: 1500, y: -220, scale: 0.8 } } }, { wall: { b: { scale: 1.25 } } }]) {
      const plan = planFor(config, 0.5), w = D.wall(Object.assign({ span: true }, config), flat)
      for (const [distance, t] of [[0, 0], [12345.6, 777.7], [987654.3, 31.4]]) {
        const fa = frameOf(plan, "a", distance, t), fb = frameOf(plan, "b", distance, t)
        const a = plan.screens.a, b = plan.screens.b
        // A wall point, as each screen's level pixels, back to whole-image pixels.
        const full = (s, f, wx, wy, rect) => {
          const px = (wx - rect.x) / rect.width * s.width, py = (wy - rect.y) / rect.height * s.height
          const shift = Math.pow(2, 16 - s.level)
          return [(f.view.x + px) * shift, (f.view.y + py) * shift]
        }
        const pa = full(a, fa, 1440, 400, w.rects.a), pb = full(b, fb, 1440, 400, w.rects.b)
        close(pa[0], pb[0], "seam x", 1e-6); close(pa[1], pb[1], "seam y", 1e-6)
        // The planes: each one's slide against the image, in whole-image pixels.
        for (let k = 0; k < 3; k++) {
          const slide = (s, f) => {
            const tile = 512, shift = Math.pow(2, 16 - s.level)
            const x = f.planes[4 * k] + f.first[2 + 2 * k] * tile, y = f.planes[4 * k + 1] + f.first[3 + 2 * k] * tile
            return [(x - f.view.x) * shift, (y - f.view.y) * shift]
          }
          const sa = slide(a, fa), sb = slide(b, fb)
          close(sa[0], sb[0], `plane ${k} slide x`, 1e-6); close(sa[1], sb[1], `plane ${k} slide y`, 1e-6)
          // And where it wraps: the same stretch of sky at both levels.
          const wa = D.wrapTiles(info, a.level).cols * 512 * Math.pow(2, 16 - a.level)
          const wb = D.wrapTiles(info, b.level).cols * 512 * Math.pow(2, 16 - b.level)
          assert.strictEqual(wa, wb, "planes wrap after the same stretch")
          // The plane's own image under each screen's corner differs by what
          // the corners differ by, give or take whole turns of the wrap.
          const sa2 = Math.pow(2, 16 - a.level), sb2 = Math.pow(2, 16 - b.level)
          const apart = (fa.planes[4 * k + 2] * sa2 - fb.planes[4 * k + 2] * sb2) - (fa.view.x * sa2 - fb.view.x * sb2)
          const turns = apart / wa
          close(turns, Math.round(turns), `plane ${k} in its wrapped image`, 1e-9)
        }
        // The camera's loop and the dolly: one camera.
        close(fa.camera.x * Math.pow(2, 16 - a.level), fb.camera.x * Math.pow(2, 16 - b.level), "loop x")
        assert.strictEqual(fa.dolly, fb.dolly)
      }
      // The box travels inside the content rectangle.
      const lead = plan.screens[plan.lead]
      for (let d = 0; d < 4e5; d += 7919) {
        const f = frameOf(plan, plan.lead, d, 0)
        const x = f.view.x / lead.unit - lead.offX, y = f.view.y / lead.unit - lead.offY
        assert.ok(x >= plan.area.x - 1e-6 && x + plan.boxW <= plan.area.x + plan.area.width + 1e-6, "box inside, across")
        assert.ok(y >= plan.area.y - 1e-6 && y + plan.boxH <= plan.area.y + plan.area.height + 1e-6, "box inside, down")
      }
    }
    // A screen on its own is worked out exactly as before.
    const alone = { area: D.contentAt(info, 15, image.content), screenW: 2880, screenH: 1920, phase: 1.1, tile: 512, margin: 64,
                    layered: true, factors: [0.5, null], wrapW: 46 * 512, wrapH: 32 * 512 }
    alone.origin = D.travelOrigin(alone.area, 2880, 1920)
    const f = D.frame(4321.5, 99, alone), v = D.viewAt(4321.5, alone.area, 2880, 1920, 1.1), cam = D.sway(99, D.LOOP_PX, 1.1)
    assert.deepStrictEqual(f.view, v); assert.deepStrictEqual(f.camera, cam)
    const at = D.planeView(v, alone.origin, cam, 0.5)
    assert.strictEqual(f.planes[0], at.x - f.first[2] * 512)
  }

  // The dolly's centre is one point of the wall: as each screen sees it, it
  // is the same point of the image.
  {
    const config = { wall: { b: { x: 1500, y: -220, scale: 0.8 } } }
    const plan = planFor(config, 0.5), w = D.wall(Object.assign({ span: true }, config), flat)
    const centre = name => {
      const s = plan.screens[name], r = w.rects[name]
      return [r.x + s.centreX / s.width * r.width, r.y + s.centreY / s.height * r.height]
    }
    close(centre("a")[0], centre("b")[0], "centre x", 1e-6); close(centre("a")[1], centre("b")[1], "centre y", 1e-6)
    close(centre("a")[0], w.bounds.x + w.bounds.width / 2, "the box's middle", 1e-6)
  }

  // Room for what the relief and dolly bring in: as a screen alone has, or
  // more when the centre is far away.
  assert.strictEqual(D.spanMargin(1730, 2.5 * 4.3, 0.03), 64 + 48)
  assert.strictEqual(D.spanMargin(900, 1, 0.012), 64)
  assert.ok(D.spanMargin(4000, 10.8, 0.03) >= 10.8 * 0.002 * 4000 + 0.03 * 4000)

  // The room each screen keeps is for the strongest depth, whatever is set,
  // and the key changes exactly when a screen's level or its count of tiles does.
  {
    const deep = Object.assign({}, image, { topRate: 3.632, reliefRate: 0.012 })
    const planOf = config => D.spanDrift(deep, 0.5, D.wall(Object.assign({ span: true }, config), flat), screens)
    const plan = planOf({})
    assert.strictEqual(plan.screens.a.margin, D.spanMargin(plan.screens.a.reach, 1.5 * 3.632, 1.5 * 0.012))
    assert.strictEqual(plan.screens.a.margin, 112)
    assert.strictEqual(planFor({}, 0.5).screens.a.margin, 64, "no depth layers: as a screen alone")
    // Up to the depth the room is kept for, the setting changes nothing; past
    // it the room grows with it, and the key says so when the tiles change.
    const withDepth = depth => D.spanDrift(Object.assign({}, deep, { depth }), 0.5, D.wall({ span: true }, flat), screens)
    assert.strictEqual(D.spanKey(withDepth(1)), D.spanKey(plan))
    assert.strictEqual(D.spanKey(withDepth(1.5)), D.spanKey(plan))
    assert.strictEqual(withDepth(2.5).screens.a.margin, D.spanMargin(plan.screens.a.reach, 2.5 * 3.632, 2.5 * 0.012))
    assert.ok(withDepth(2.5).screens.a.margin > plan.screens.a.margin)
    assert.notStrictEqual(D.spanKey(withDepth(4)), D.spanKey(plan))
    assert.strictEqual(plan.screens.a.shape, "15.6.4.7.5")
    assert.strictEqual(D.spanKey(plan), "a:15.6.4.7.5,b:14.4.3.4.3")
    assert.strictEqual(D.spanKey(null), "")
    // Moved a little, nothing reloads; resized past a tile's worth, it does.
    assert.strictEqual(D.spanKey(planOf({ wall: { b: { x: 1444, y: 3 } } })), D.spanKey(plan))
    assert.notStrictEqual(D.spanKey(planOf({ wall: { b: { scale: 0.8 } } })), D.spanKey(plan))
    assert.strictEqual(D.spanKey(planOf({ wall: { b: { scale: 0.9 } } })), D.spanKey(planOf({ wall: { b: { scale: 0.901 } } })))
  }

  // The shared clock: where the view is depends on the time alone, however
  // often each screen asks.
  {
    const start = { t: 10, s: 100, ramp: 0, at: 0, moving: true }
    let often = start, seldom = start
    for (let ms = 1000 / 120; ms <= 20000 + 1e-6; ms += 1000 / 120) often = D.clockAdvance(often, ms, 8)
    for (let ms = 1000 / 24; ms <= 20000 + 1e-6; ms += 1000 / 24) seldom = D.clockAdvance(seldom, ms, 8)
    close(often.at, seldom.at, "same moment", 1e-6)
    close(often.s, seldom.s, "same distance at 120 and 24 a second", 1e-3)
    close(often.t, seldom.t, "same time", 1e-4)
    // Up to speed after the easing: 20 s less half the ramp.
    close(often.t, 10 + 20 - D.EASE_SECONDS / 2, "eased away", 1e-3)
    close(often.s, 100 + 8 * (20 - D.EASE_SECONDS / 2), "distance", 1e-2)
    assert.strictEqual(often.ramp, 1)
    // Read a little either side of the moment it was brought to.
    close(D.clockRead(often, often.at + 5, 8).s, often.s + 8 * 0.005, "5 ms on")
    close(D.clockRead(often, often.at - 5, 8).s, often.s - 8 * 0.005, "5 ms back")
    // Told to stop, it eases to rest and stays there however long it is left.
    const stopping = Object.assign({}, often, { moving: false })
    const rest = D.clockAdvance(stopping, often.at + 60000, 8)
    close(rest.s, often.s + 8 * D.EASE_SECONDS / 2, "eased to rest", 1e-2)
    assert.strictEqual(rest.ramp, 0)
    assert.deepStrictEqual(D.clockAdvance(rest, rest.at + 5000, 8), Object.assign({}, rest, { at: rest.at + 5000 }), "at rest nothing moves")
    // A stall while moving counts as one second.
    const stalled = D.clockAdvance(often, often.at + 30000, 8)
    close(stalled.s, often.s + 8, "one second's worth", 1e-6)
    // Time standing still or running backwards changes nothing.
    assert.strictEqual(D.clockAdvance(often, often.at, 8), often)
    assert.strictEqual(D.clockAdvance(often, often.at - 10, 8), often)
  }
  // A screen's reading of the time: whole frames, leaning toward the clock.
  {
    let local = 0, now = 0, worst = 0
    // A display that says 60 a second and shows 59.94: the count runs fast.
    for (let i = 0; i < 6000; i++) {
      now += 1000 / 59.94 + (i % 2 ? 1.5 : -1.5)      // the clock's jitter
      local = D.clockFollow(local, 1000 / 60, now)
      if (i > 600) worst = Math.max(worst, Math.abs(local - now))
    }
    assert.ok(worst < 3, `stays with the clock: ${worst} ms`)
    // Its steps stay even despite the jitter.
    let last = local, uneven = 0
    for (let i = 0; i < 600; i++) {
      now += 1000 / 60 + (i % 2 ? 1.5 : -1.5)
      local = D.clockFollow(local, 1000 / 60, now)
      uneven = Math.max(uneven, Math.abs(local - last - 1000 / 60)); last = local
    }
    assert.ok(uneven < 0.1, `even steps: ${uneven} ms`)
    assert.strictEqual(D.clockFollow(0, 16, 5000), 5000, "far off, it takes the clock's time")
    assert.strictEqual(D.clockFollow(NaN, 16, 5000), 5000)
  }
}

console.log("drift: ok")
