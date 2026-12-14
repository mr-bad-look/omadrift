import QtQuick
import QtQuick.Effects
import QtQuick.Shapes
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Drift.js" as Drift

// Omadrift's picker, laid out like Omarchy's own for themes and backgrounds:
// a row of slanted pictures to page through, shown straight over the desktop,
// with a ribbon of categories above it that says which pictures the row holds.
// Under it, every connected screen in miniature, showing what it would look
// like with the picture in the middle, and the drift's settings.
//
// The slanted cards (a parallelogram mask over each picture, and how the row
// is laid out) are adapted from Omarchy's shell/plugins/image-picker/
// ImagePicker.qml, Copyright (c) David Heinemeier Hansson, MIT License: see
// THIRD-PARTY-NOTICES.md.
//
// A choice goes to every screen, or to the one picked in the miniatures. A
// picture paged to is a preview until it is applied (the Apply button under
// it, Enter, or a click on it); a setting takes effect at once.
// Everything is written to ~/.config/omadrift/config.json, which the service
// follows live.
//
// With more than one screen, "Span screens" shows one picture, still or
// drifting, across the screens that share a choice, and "Arrange" shrinks
// the picker to a small panel in
// which the screens are moved and resized until the picture lines up across
// their edges; the real screens follow as it is done.
Item {
  id: root

  // Injected by omarchy-shell.
  property var shell: null
  property var manifest: null
  property var service: null

  property bool opened: false
  // Opens on the screen the payload names (the bar button's own), else where
  // the compositor puts it: the focused one.
  function open(payload) {
    var wanted = ""
    try { wanted = String((JSON.parse(payload || "{}") || {}).screen || "") } catch (e) {}
    var on = null
    for (var candidate of Quickshell.screens) if (candidate.name === wanted) on = candidate
    window.screen = on
    if (service) service.lookForImages()
    target = ""
    zone = 0
    endArrange()
    selectShown(true)
    opened = true
  }
  function close() { endArrange(); opened = false }
  onOpenedChanged: if (!opened) endArrange()
  // Closed from inside: the shell is told, so it forgets the picker is open.
  function dismiss() {
    opened = false
    if (shell && manifest && manifest.id) shell.hide(manifest.id)
  }

  DriftState { id: settings }

  readonly property color foreground: Commons.Color.popups.text
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property string fontFamily: Style.font.family

  // ---------- Screens ----------

  readonly property var scenes: service ? service.sceneList : []
  readonly property var screenNames: scenes.map(function(s) { return s.name })
  // The screen a choice is for; "" for all of them.
  property string target: ""
  onScreenNamesChanged: {
    if (target !== "" && screenNames.indexOf(target) < 0) target = ""
    endArrange()
  }
  readonly property var targetScenes: scenes.filter(function(s) { return root.target === "" || s.name === root.target })
  // The screen the settings rows speak for: the one picked, else the first
  // that drifts, else the first.
  readonly property var lead: {
    for (var s of targetScenes) if (s.show === "drift") return s
    return targetScenes.length > 0 ? targetScenes[0] : null
  }
  // Picking a screen puts what it shows in the middle, unless a picture has
  // been paged to already: that one stays, ready to be shown there.
  function pickScreen(name) {
    if (together) { remind(); return }
    target = target === name || screenNames.length < 2 ? "" : name
    followTarget()
  }
  function nextScreen(step) {
    if (screenNames.length < 2) return
    if (together) { remind(); return }
    var all = [""].concat(screenNames)
    target = all[(all.indexOf(target) + step + all.length) % all.length]
    followTarget()
  }

  // ---------- One picture across the screens ----------
  //
  // The service's wall (Drift.wall): every screen's rectangle on it, which
  // screens share one picture (the members) and the box around those.
  readonly property bool spanOn: settings.installed && settings.config.span === true
  readonly property var wall: service ? service.wallNow : ({ members: [], rects: ({}), bounds: null })
  // Switched on, no screen keeps a picture of its own (Drift.withSpan): all
  // of them share the one.
  function toggleSpan() {
    if (screenNames.length < 2) return
    if (spanOn) endArrange()
    settings.write(Drift.withSpan(settings.fresh(), screenNames, !spanOn))
  }
  // While one picture goes across the screens a choice is for all of them:
  // no screen can be picked to be set on its own, which would take it out of
  // the picture. A try at it lights the line that says so.
  readonly property bool together: spanOn && screenNames.length > 1
  onTogetherChanged: if (together && target !== "") { target = ""; followTarget() }
  property bool reminding: false
  function remind() { reminding = true; remindOver.restart() }
  Timer { id: remindOver; interval: 2200; onTriggered: root.reminding = false }
  function boxAround(names) {
    var x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity
    for (var name of names) {
      var r = wall.rects[name]
      if (!r) continue
      x0 = Math.min(x0, r.x); y0 = Math.min(y0, r.y)
      x1 = Math.max(x1, r.x + r.width); y1 = Math.max(y1, r.y + r.height)
    }
    return x1 > x0 ? Qt.rect(x0, y0, x1 - x0, y1 - y0) : Qt.rect(0, 0, 0, 0)
  }
  // The span as the miniatures show it: the screens sharing a picture now,
  // or, with a picture paged to, the ones that would once it is shown. Shown
  // on every screen, all of them share it; shown on one, that one leaves.
  readonly property var preview: {
    var names = wall.members
    if (spanOn && browsing && entry && entry.here && !shownAlready) {
      if (target === "") names = screenNames.length > 1 ? screenNames : []
      else {
        names = names.filter(function(n) { return n !== root.target })
        if (names.length < 2) names = []
      }
    }
    return { names: names, box: boxAround(names) }
  }
  // Where a screen sits in the miniatures: on the wall while pictures are
  // spanned, else as the compositor has it.
  function deskRect(scene) {
    var r = spanOn ? wall.rects[scene.name] : null
    return r || scene.modelData
  }
  // The picture the members show between them, a still or a drifting image;
  // null when it is the soft glow, which each screen makes for itself.
  readonly property var spanEntry: {
    for (var s of scenes) {
      if (wall.members.indexOf(s.name) < 0) continue
      return s.show === "photo" || s.show === "drift" ? entryOfKey(keyOf(s)) : null
    }
    return null
  }
  // The part of a drifting image the screens show between them (the box
  // around them on the wall), as shares of its picture: where the view is
  // now, or, for one not shown yet, the middle at the zoom it would start at.
  function spanRegionFor(e, pending, names, tick) {
    if (!e || e.kind !== "drift") return Qt.rect(0, 0, 1, 1)
    if (!pending && service) {
      var now = service.spanLooking()
      if (now) return Qt.rect(now.x, now.y, now.width, now.height)
    }
    var content = e.content, box = boxAround(names)
    if (!content || !(content.width > 0) || !(box.width > 0) || !service) return Qt.rect(0.3, 0.3, 0.4, 0.4)
    // The sharpest screen's pixels to a wall unit, as the service works it out.
    var most = 0
    for (var screen of service.spanScreens) {
      var r = wall.rects[screen.name]
      if (r && names.indexOf(screen.name) >= 0) most = Math.max(most, screen.dpr / r.scale)
    }
    var zoom = e.zoom > 0 ? e.zoom : 0.5
    var w = box.width * most / (content.width * zoom), h = box.height * most / (content.height * zoom)
    // Too wide for the image, the zoom is taken closer until the box fits.
    while ((w > 1 || h > 1) && zoom < 1) { w /= 2; h /= 2; zoom *= 2 }
    w = Math.min(1, w); h = Math.min(1, h)
    return Qt.rect((1 - w) / 2, (1 - h) / 2, w, h)
  }
  readonly property rect spanRegion: spanRegionFor(spanEntry, false, wall.members, tick)

  // Arranging: the screens' places on the wall, tried on the real screens as
  // they are changed (the service's tryWall) and saved when a drag ends or
  // the keys rest. `trial` is the arrangement being tried, for every screen.
  property bool arranging: false
  // The service holds every drift still meanwhile, and draws the alignment
  // guide on the spanned screens while `guide` is on (g).
  property bool guide: false
  onArrangingChanged: { if (!arranging) guide = false; if (service) service.arranging = arranging }
  onGuideChanged: if (service) service.guide = arranging && guide
  property string moving: ""
  property var trial: null
  property rect viewBox: Qt.rect(0, 0, 1, 1)
  function startArrange() {
    if (!spanOn || screenNames.length < 2 || !service) return
    var now = {}
    for (var name of screenNames) {
      var r = wall.rects[name]
      if (r) now[name] = { x: r.x, y: r.y, scale: r.scale }
    }
    trial = now
    var own = window.screen ? window.screen.name : ""
    moving = target !== "" ? target : (screenNames.filter(function(n) { return n !== own })[0] || screenNames[0])
    hovered = null
    arranging = true
    frameView(true)
  }
  function endArrange() {
    if (!arranging) return
    arranging = false
    if (saveSoon.running) { saveSoon.stop(); saveTrial() }
    stopTrying.restart()
  }
  function place(name, change) {
    if (!arranging || !trial || !trial[name]) return
    var next = Object.assign({}, trial)
    next[name] = Object.assign({}, trial[name], change)
    trial = next
    service.tryWall(next)
  }
  function saveTrial() {
    // With any screen moved from where it sits by default, every screen's
    // place is written down: the defaults are worked out from the first
    // screen listed, and so would shift under the others if the screens came
    // back in another order. With none moved, nothing is.
    if (trial) {
      var moved = Object.keys(Drift.wallAdjusted(trial, service.wallDefaults())).length > 0
      settings.write(Drift.withWall(settings.fresh(), "", moved ? trial : ({})))
    }
    frameView(false)
  }
  function nudge(dx, dy) {
    var r = wall.rects[moving]
    if (!r) return
    place(moving, { x: r.x + dx, y: r.y + dy })
    saveSoon.restart()
  }
  // Larger or smaller by a share of its size, its centre where it was.
  function resize(name, by) {
    var r = wall.rects[name]
    if (!r) return
    place(name, Drift.wallResized(r, r.scale * (1 + by)))
    saveSoon.restart()
  }
  // Back to where the screens sit with nothing arranged by hand.
  function resetArrange() {
    if (!arranging) return
    saveSoon.stop()
    trial = service.wallDefaults()
    service.tryWall(trial)
    settings.write(Drift.withWall(settings.fresh(), "", Drift.wallAdjusted(trial, trial)))
    frameView(true)
  }
  function nextMoving(step) {
    var i = screenNames.indexOf(moving)
    moving = screenNames[(i + step + screenNames.length) % screenNames.length]
  }
  // The part of the wall the arrange view shows: every screen with room
  // around it. Kept while a screen is dragged, so nothing shifts under the
  // pointer, and taken again when a screen has left it or it has grown far
  // too large.
  function frameView(always) {
    var all = boxAround(screenNames)
    if (!(all.width > 0)) return
    var v = viewBox
    var inside = all.x >= v.x && all.y >= v.y && all.x + all.width <= v.x + v.width && all.y + all.height <= v.y + v.height
    var loose = all.width < 0.55 * v.width && all.height < 0.55 * v.height
    if (!always && inside && !loose) return
    var room = 0.07 * Math.max(all.width, all.height)
    viewBox = Qt.rect(all.x - room, all.y - room, all.width + 2 * room, all.height + 2 * room)
  }
  Timer { id: saveSoon; interval: 350; onTriggered: root.saveTrial() }
  // The saved arrangement has reached the service by now: stop trying.
  Timer { id: stopTrying; interval: 900; onTriggered: if (!root.arranging && root.service) root.service.tryWall(null) }
  readonly property string arrangeHint: "Drag (Shift: no snap) · wheel or = − resizes · arrows nudge (Shift 10) · Tab screen · g guide · 0 reset · Esc done"

  // ---------- Pictures ----------

  readonly property string usualWallpaper: Quickshell.env("HOME") + "/.local/state/omarchy/current/background"
  readonly property var groupNames: ({ roman: "Roman Space Telescope", hubble: "Hubble Space Telescope",
                                       webb: "Webb Space Telescope", classic: "Spaceflight", aerospace: "Aerospace" })
  // Every picture there is, each with the category it belongs to.
  readonly property var allEntries: {
    var out = []
    if (!service) return out
    for (var image of service.images) {
      out.push({ key: "drift:" + image.name, kind: "drift", category: Drift.categoryOf("drift"), name: image.name, title: image.title,
                 line: "Drifts" + (image.layers ? ", with depth" : "") + (image.telescope ? " · " + image.telescope : ""),
                 credit: image.credit, thumb: image.thumbPath, here: image.here, zoom: image.zoom, download: image.download,
                 content: image.content })
    }
    for (var photo of service.photos) {
      out.push({ key: "photo:" + photo.name, kind: "photo", category: Drift.categoryOf("photo", photo.group, photo.category),
                 name: photo.name, title: photo.title,
                 line: "Still" + (groupNames[photo.group] ? " · " + groupNames[photo.group] : ""),
                 credit: photo.credit, thumb: service.share + "photos/" + (photo.thumb || photo.file), here: true,
                 whole: photo.fit === "whole" })
    }
    out.push({ key: "glow", kind: "glow", category: Drift.categoryOf("glow"), name: "", title: "Soft glow",
               line: "A dim, soft wash of the drift image's colours", credit: "", thumb: "", here: true })
    out.push({ key: "wallpaper", kind: "wallpaper", category: Drift.categoryOf("wallpaper"), name: "", title: "Usual wallpaper",
               line: "Leave the screen to Omarchy's own background", credit: "", thumb: usualWallpaper, here: true })
    return out
  }
  // The ribbon above the row: the categories that hold a picture, "All"
  // first (Drift.categoryList), and the one whose pictures the row shows.
  readonly property var categories: Drift.categoryList(allEntries)
  property string category: "all"
  function hasCategory(key) {
    for (var c of categories) if (c.key === key) return true
    return false
  }
  onCategoriesChanged: if (!hasCategory(category)) category = "all"
  // The pictures in the row: those of the category.
  readonly property var entries: Drift.inCategory(allEntries, category)
  onEntriesChanged: if (at >= entries.length) at = Math.max(0, entries.length - 1)
  property int at: 0
  // Paged through since the picker opened, a screen was picked or a picture
  // was shown: only then do the miniatures show the picture in the middle.
  property bool browsing: false
  readonly property var entry: entries.length > 0 ? entries[Math.max(0, Math.min(at, entries.length - 1))] : null

  function keyOf(scene) {
    if (scene.show === "drift") return "drift:" + scene.plan.image
    if (scene.show === "photo") return scene.photo ? "photo:" + scene.photo.name : ""
    return scene.show
  }
  // Where a picture sits in the row; -1 when the category leaves it out.
  function indexOfKey(key) {
    for (var i = 0; i < entries.length; i++) if (entries[i].key === key) return i
    return -1
  }
  function entryOfKey(key) {
    for (var e of allEntries) if (e.key === key) return e
    return null
  }
  // Put what the target shows now in the middle. The row keeps its category
  // while that picture is in it; opening, or when it is not, the row turns to
  // the picture's own category.
  function selectShown(opening) {
    var scene = targetScenes.length > 0 ? targetScenes[0] : null
    var shown = scene ? entryOfKey(keyOf(scene)) : null
    // Opened, the row holds every picture; later, what is shown is found in
    // its own category if the one in the row hasn't it.
    if (opening) category = "all"
    else if (shown && indexOfKey(shown.key) < 0) category = hasCategory(shown.category) ? shown.category : "all"
    var i = shown ? indexOfKey(shown.key) : -1
    if (i >= 0) at = i
    browsing = false
    landed = false
  }
  // After the target has changed: what it shows goes in the middle, unless a
  // picture has been paged to. A category's first picture, put there by the
  // change of category, gives way only if the category has what is shown.
  function followTarget() {
    if (!browsing) { selectShown(); return }
    if (!landed) return
    var scene = targetScenes.length > 0 ? targetScenes[0] : null
    var i = scene ? indexOfKey(keyOf(scene)) : -1
    if (i >= 0) { at = i; browsing = false; landed = false }
  }
  // Another category's pictures in the row. A picture paged to stays in the
  // middle if the category has it; else the one the target shows; else the
  // category's first, which waits for Enter as a picture paged to does but
  // gives way at the next change of category (`landed`).
  property bool landed: false
  function pickCategory(key) {
    if (key === category || !hasCategory(key)) return
    var paged = browsing && !landed && entry ? entry.key : ""
    category = key
    var scene = targetScenes.length > 0 ? targetScenes[0] : null
    var kept = paged !== "" ? indexOfKey(paged) : -1
    var shown = scene ? indexOfKey(keyOf(scene)) : -1
    if (kept >= 0) at = kept
    else if (shown >= 0) { at = shown; browsing = false; landed = false }
    else { at = 0; browsing = entries.length > 0; landed = true }
  }
  // The next category along the ribbon; round to the other end with `round`.
  function stepCategory(by, round) {
    var i = 0, n = categories.length
    for (var c = 0; c < n; c++) if (categories[c].key === category) i = c
    var next = round ? (i + by + n) % n : Math.max(0, Math.min(n - 1, i + by))
    if (n > 0) pickCategory(categories[next].key)
  }
  // To a picture of the row, as one paged to.
  function pageTo(index) {
    if (entries.length === 0) return
    at = Math.max(0, Math.min(index, entries.length - 1))
    browsing = true
    landed = false
  }
  function step(by) {
    if (entries.length > 0) pageTo((at + by + entries.length) % entries.length)
  }
  // Whether every screen the choice is for shows this picture already.
  readonly property bool shownAlready: {
    if (!entry || targetScenes.length === 0) return false
    for (var s of targetScenes) if (keyOf(s) !== entry.key) return false
    return true
  }
  // The picture in the middle is not what the screens in question show: it
  // waits to be applied. And what the button that does it says.
  readonly property bool waiting: !!entry && entry.here === true && !shownAlready
  readonly property string applyLabel: scenes.length < 2 ? "Apply" : target === "" ? "Apply to every screen" : "Apply to " + target
  function show(e) {
    if (!e || !e.here) return
    var patch = { enabled: true }
    if (e.kind === "drift") {
      patch.show = "drift"
      patch.image = e.name
      // An image new to a screen starts at its own zoom; one already there keeps the zoom it has.
      for (var s of targetScenes) if (s.plan.image !== e.name || s.plan.source !== "") patch.zoom = e.zoom
    }
    else if (e.kind === "photo") { patch.show = "photo"; patch.photo = e.name }
    else patch.show = e.kind
    settings.change(target, patch, screenNames)
    browsing = false
    landed = false
  }

  // ---------- Settings ----------

  readonly property var rows: {
    var switches = [
      { value: "on", label: "Drift on", tip: "Omadrift on or off for every screen. Off shows the usual wallpaper. (o)" },
      { value: "behindWindows", label: "Behind windows", tip: "Keep drifting under tiled windows too; costs a redraw every frame there. (w)" } ]
    if (screenNames.length > 1) switches.push({ value: "span", label: "Span screens",
      tip: "One picture, still or drifting, across all the screens, each showing its part of it; they are then set together. (s)" })
    if (screenNames.length > 1 && spanOn) switches.push({ value: "arrange", label: "Arrange",
      tip: "Move and resize the screens until the picture lines up across their edges. (r)" })
    return [
    { key: "speed", label: "Speed", options: [
      { value: 0, label: "Still", tip: "The view holds where it is. With depth on, the stars still shift a little." },
      { value: 1, label: "Barely", tip: "The slowest pan: you have to watch for it." },
      { value: 2, label: "Slow", tip: "The usual pace: you notice it has moved, not that it is moving." },
      { value: 4, label: "Steady", tip: "Plainly moving, still calm." },
      { value: 8, label: "Brisk", tip: "The fastest pan, and the easiest way to see the depth." } ] },
    { key: "depth", label: "Depth", options: [
      { value: 0, label: "Flat", tip: "One layer: the picture as it was taken, nothing shifts." },
      { value: 1, label: "True", tip: "Stars shift against the nebula about as far as their distances would make them. The distances are approximate." },
      { value: 1.5, label: "Deeper", tip: "The same shift, exaggerated one and a half times." },
      { value: 2.5, label: "Deepest", tip: "Exaggerated two and a half times: the easiest to see." } ] },
    { key: "zoom", label: "Zoom", options: [
      { value: 1, label: "Full", tip: "Every pixel of the image, one to one." },
      { value: 0.5, label: "Half", tip: "Half size: sharp, with more of the image on screen." },
      { value: 0.25, label: "Quarter", tip: "A wider view, with larger shapes and fewer single stars." },
      { value: 0.125, label: "Eighth", tip: "The widest view: whole clouds at once." } ] },
    { key: "blacks", label: "Blacks", options: [
      { value: 0, label: "As shot", tip: "The image's own levels." },
      { value: 0.3, label: "Deep", tip: "Darkens the dark sky a little; bright nebula and stars barely change." },
      { value: 0.6, label: "Deeper", tip: "A darker sky, so windows and text stand out more." },
      { value: 1, label: "Deepest", tip: "The darkest sky: the nebula glows out of near black." } ] },
    { key: "quality", label: "Quality", options: [
      { value: "full", label: "Full", tip: "Redraws on every frame the display shows. The smoothest, and the most power." },
      { value: "balanced", label: "Balanced", tip: "Redraws about 60 times a second." },
      { value: "efficient", label: "Efficient", tip: "Redraws only as often as the motion needs." },
      { value: "light", label: "Light", tip: "As Efficient, with depth off: the least power." } ] },
    { key: "switches", label: "", options: switches }
    ]
  }
  // Rows as the two columns show them: three on the left, three on the right.
  readonly property var columns: [[0, 1, 2], [3, 4, 5]]

  // Whether the screens a choice is for differ in a setting.
  function mixed(key) {
    for (var s of targetScenes) if (JSON.stringify(s[key]) !== JSON.stringify(targetScenes[0][key])) return true
    return false
  }
  function distance(key, a, b) {
    if (key === "speed" && (a === 0 || b === 0)) return a === b ? 0 : Infinity
    if (key === "speed" || key === "zoom") return Math.abs(Math.log(a / b))
    return Math.abs(a - b)
  }
  // The option nearest the setting in use; -1 when the screens differ.
  function currentIndex(row) {
    if (!lead || row.key === "switches" || mixed(row.key)) return -1
    var value = lead[row.key], options = row.options, best = 0
    if (row.key === "quality") {
      for (var q = 0; q < options.length; q++) if (options[q].value === value) return q
      return 1
    }
    for (var i = 1; i < options.length; i++) {
      if (distance(row.key, options[i].value, value) < distance(row.key, options[best].value, value)) best = i
    }
    return best
  }
  function isOn(row, index) {
    if (row.key !== "switches") return index === currentIndex(row)
    var which = row.options[index].value
    return which === "on" ? settings.on : which === "behindWindows" ? settings.behindWindows : which === "span" ? spanOn : false
  }
  // A setting that can't be chosen: nothing drifting to set it for, a zoom the
  // tiles or the screen don't allow, depth without the layers.
  function usable(row, option) {
    if (row.key === "switches") return true
    if (!lead || lead.show !== "drift") return false
    if (row.key === "zoom") return option.value <= lead.maxZoom && option.value >= lead.minZoom
    if (row.key === "depth" && option.value > 0) return lead.layersAvailable && lead.quality !== "light"
    return true
  }
  function choose(row, option) {
    if (!usable(row, option)) return
    if (row.key === "switches") {
      if (option.value === "on") settings.toggle()
      else if (option.value === "span") toggleSpan()
      else if (option.value === "arrange") startArrange()
      else settings.set({ behindWindows: !settings.behindWindows })
      return
    }
    var patch = {}
    patch[row.key] = option.value
    settings.change(target, patch, screenNames)
  }
  // How long the view takes to cross the image once at a speed, at the zoom
  // in use (screens sharing a drifting image: the box they fill between
  // them), and how long the nearest stars take to cross the screen at a depth
  // setting, at the speed in use. 0 when there is nothing to say. Estimates.
  function crossSeconds(speed) {
    if (!lead || lead.show !== "drift" || !(speed > 0)) return 0
    var across = lead.spanned ? service.spanPlan : null
    var travel = across ? across.area.width - across.boxW : lead.area ? lead.area.width - lead.screenW : 0
    return travel > 0 ? Drift.period(travel, speed, 1) / 2 : 0
  }
  function nearestSeconds(depth) {
    if (!lead || lead.show !== "drift" || !(lead.speed > 0) || !(depth > 0) || !lead.layersAvailable || !(lead.topRate > 0)) return 0
    var mine = lead.spanned
    var width = mine && mine.unit > 0 ? mine.width / mine.unit : lead.screenW
    return width / (lead.speed * (1 + depth * lead.topRate))
  }
  function duration(seconds) {
    if (seconds < 90) return Math.max(1, Math.round(seconds)) + " s"
    if (seconds < 3600) return Math.round(seconds / 60) + " min"
    return (Math.round(seconds / 360) / 10) + " h"
  }
  // The same for the setting in use, short, to stand beside its row.
  function note(row) {
    if (!lead || lead.show !== "drift" || mixed(row.key)) return ""
    if (row.key === "speed") {
      var cross = crossSeconds(lead.speed)
      return cross > 0 ? "across in about " + duration(cross) : ""
    }
    if (row.key === "depth") {
      var near = lead.quality === "light" ? 0 : nearestSeconds(lead.depth)
      return near > 0 ? "nearest stars cross in " + duration(near) : ""
    }
    return ""
  }

  // What a choice comes to, in figures, for the line under the settings.
  function figure(row, option) {
    if (row.key === "category") return ""
    if (row.key === "switches") {
      if (option.value !== "span" && option.value !== "arrange") return ""
      if (spanOn && wall.members.length > 1 && spanEntry === null) return "The soft glow is each screen's own: a still or a drifting image goes across them."
      return spanOn && wall.members.length < 2 ? "No screens share a picture now: show one on all screens." : ""
    }
    if (!lead || lead.show !== "drift") return "Nothing drifts on " + (target || "these screens") + "."
    if (row.key === "speed") {
      if (option.value === 0) return ""
      var cross = crossSeconds(option.value)
      return option.value + " pixels a second" + (cross > 0 ? ": across the image in about " + duration(cross) + "." : ".")
    }
    if (row.key === "depth") {
      if (option.value === 0) return ""
      if (!lead.layersAvailable) return "This image has no depth layers."
      if (lead.quality === "light") return "Off while Quality is Light."
      var near = nearestSeconds(option.value)
      return near > 0 ? "The nearest stars cross the screen in about " + duration(near) + "." : ""
    }
    if (row.key === "zoom") {
      if (option.value > lead.maxZoom) return "Needs the full-detail tiles (setup --full)."
      // Sharing the image with other screens, the zoom is the sharpest
      // screen's and the figures are for all of them together.
      var across = lead.spanned ? service.spanPlan : null
      if (option.value < lead.minZoom) return across ? "The image would no longer fill the screens." : "The image would no longer fill the screen."
      if (across) return Math.min(100, Math.round(100 * across.boxW / (across.area.width * option.value / across.zoom)))
        + "% of the image's width across the screens" + (across.lead ? ", pixel for pixel on " + across.lead + "." : ".")
      var area = lead.area
      return area && lead.zoom > 0 ? Math.min(100, Math.round(100 * lead.screenW / (area.width * option.value / lead.zoom))) + "% of the image's width on screen." : ""
    }
    if (row.key === "blacks") return option.value > 0 ? "Dark sky at " + Math.round(100 * Math.pow(0.16, option.value)) + "% of its brightness." : ""
    return ""
  }

  // ---------- What it costs ----------
  //
  // The shell's memory, the graphics memory it holds and its share of the
  // graphics card's time, read every two seconds while the picker is open.
  // Omadrift runs inside the shell, so the figures are the whole shell's: the
  // bar and its other plugins with it. The graphics figures come from the
  // kernel's per-client counters (/proc/<pid>/fdinfo, drm-*), which not every
  // driver keeps: what is missing is left out.
  readonly property string costScript: `pid=$PPID
rss=$(awk '/^VmRSS:/ { print $2 }' "/proc/$pid/status" 2>/dev/null)
cat /proc/$pid/fdinfo/* 2>/dev/null | awk -v rss="$rss" '
function unit(u) { return u == "KiB" ? 1 : u == "MiB" ? 1024 : u == "GiB" ? 1048576 : 1 / 1024 }
function flush() { if (id != "" && !(id in seen)) { seen[id] = 1; ns += e; kb += (r > 0 ? r : m); if (had) engines = 1 } id = ""; e = 0; r = 0; m = 0; had = 0 }
/^pos:/ { flush() }
/^drm-client-id:/ { id = $2 }
/^drm-engine-[a-z0-9]+:/ { e += $2; had = 1 }
/^drm-resident-/ { r += $2 * unit($3) }
/^drm-memory-/ { m += $2 * unit($3) }
END { flush(); printf "%d %.0f %.0f %d", rss + 0, ns, kb, engines }'`
  // { memory, graphics, gpu }: megabytes, megabytes (-1 unknown), percent (-1 unknown).
  property var cost: null
  readonly property var costLast: ({ ns: -1, at: 0 })
  function costRead(text) {
    var f = String(text).trim().split(/\s+/).map(Number), now = Date.now()
    if (f.length < 4 || !(f[0] > 0)) return
    var gpu = -1
    if (f[3] === 1 && costLast.ns >= 0 && now > costLast.at && f[1] >= costLast.ns)
      gpu = (f[1] - costLast.ns) / ((now - costLast.at) * 1e6) * 100
    if (f[3] === 1) { costLast.ns = f[1]; costLast.at = now }
    cost = { memory: f[0] / 1024, graphics: f[2] > 0 ? f[2] / 1024 : -1, gpu: gpu }
  }
  function megabytes(mb) { return mb < 1000 ? Math.round(mb) + " MB" : (Math.round(mb / 102.4) / 10) + " GB" }
  readonly property string costLine: {
    if (!cost) return ""
    var parts = ["Shell memory " + megabytes(cost.memory)]
    if (cost.graphics >= 0) parts.push("graphics memory " + megabytes(cost.graphics))
    if (cost.gpu >= 0) parts.push("GPU " + Math.round(cost.gpu) + "%")
    return parts.join(" · ")
  }
  Process {
    id: costProbe
    command: ["sh", "-c", root.costScript]
    stdout: StdioCollector { onStreamFinished: root.costRead(text) }
  }
  Timer {
    interval: 2000; repeat: true; running: root.opened; triggeredOnStart: true
    onRunningChanged: if (!running) { root.costLast.ns = -1; root.cost = null }
    onTriggered: if (!costProbe.running) costProbe.running = true
  }

  // ---------- Keyboard ----------
  //
  // Zone 0 is the row of pictures; zone -1 the ribbon of categories above
  // it; zones 1 to 6 are the settings rows (row index + 1). Left and right
  // page through pictures, change the category (at once) or walk a row's
  // choices; up and down move between the ribbon, the pictures and the rows.
  property int zone: 0
  property int chip: 0
  readonly property var cursorRow: zone > 0 ? rows[zone - 1] : null
  readonly property var cursorOption: cursorRow ? cursorRow.options[Math.min(chip, cursorRow.options.length - 1)] : null
  function enterRow(index) {
    zone = index + 1
    var current = currentIndex(rows[index])
    chip = Math.max(0, Math.min(current >= 0 ? current : chip, rows[index].options.length - 1))
  }
  function move(dx, dy) {
    if (zone === -1) {
      if (dx !== 0) stepCategory(dx, false)
      else if (dy > 0) zone = 0
      return
    }
    if (zone === 0) {
      if (dx !== 0) step(dx)
      else if (dy > 0) enterRow(columns[0][0])
      else if (categories.length > 1) zone = -1
      return
    }
    var column = columns[0].indexOf(zone - 1) >= 0 ? 0 : 1, place = columns[column].indexOf(zone - 1)
    if (dy !== 0) {
      if (place + dy < 0) zone = 0
      else if (place + dy < columns[column].length) enterRow(columns[column][place + dy])
      return
    }
    if (chip + dx >= 0 && chip + dx < cursorRow.options.length) chip += dx
    else if (column + dx >= 0 && column + dx < columns.length) {
      enterRow(columns[column + dx][place])
      chip = dx > 0 ? 0 : cursorRow.options.length - 1
    }
  }
  function activate() {
    if (zone === -1) zone = 0
    else if (zone === 0) show(entry)
    else choose(cursorRow, cursorOption)
  }
  // While arranging: Tab or a digit picks a screen, the arrows move it, plus
  // and minus resize it, 0 puts every screen back, Esc or Enter is done.
  function arrangeKey(event) {
    var k = Util.readingKey(event), text = String(event.text || "").toLowerCase()
    var plain = !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier))
    var shift = !!(event.modifiers & Qt.ShiftModifier)
    var far = shift ? 10 : 1, much = shift ? 0.01 : 0.001
    event.accepted = true
    if (event.key === Qt.Key_Escape || event.key === Qt.Key_Return || event.key === Qt.Key_Enter) endArrange()
    else if (event.key === Qt.Key_Backtab || (event.key === Qt.Key_Tab && shift)) nextMoving(-1)
    else if (event.key === Qt.Key_Tab) nextMoving(1)
    else if (k === Qt.Key_Left || (plain && text === "h")) nudge(-far, 0)
    else if (k === Qt.Key_Right || (plain && text === "l")) nudge(far, 0)
    else if (event.key === Qt.Key_Up || (plain && text === "k")) nudge(0, -far)
    else if (event.key === Qt.Key_Down || (plain && text === "j")) nudge(0, far)
    else if (event.key === Qt.Key_Plus || event.key === Qt.Key_Equal) resize(moving, much)
    else if (event.key === Qt.Key_Minus || event.key === Qt.Key_Underscore) resize(moving, -much)
    else if (event.key === Qt.Key_0) resetArrange()
    else if (plain && text === "g") guide = !guide
    else if (plain && /^[1-9]$/.test(text) && Number(text) <= screenNames.length) moving = screenNames[Number(text) - 1]
    else event.accepted = false
  }
  function key(event) {
    if (arranging) { arrangeKey(event); return }
    var k = Util.readingKey(event), text = String(event.text || "").toLowerCase()
    var plain = !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier))
    event.accepted = true
    if (event.key === Qt.Key_Escape) dismiss()
    else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) activate()
    else if (event.key === Qt.Key_Backtab || (event.key === Qt.Key_Tab && (event.modifiers & Qt.ShiftModifier))) nextScreen(-1)
    else if (event.key === Qt.Key_Tab) nextScreen(1)
    else if (k === Qt.Key_Left || (plain && text === "h")) move(-1, 0)
    else if (k === Qt.Key_Right || (plain && text === "l")) move(1, 0)
    else if (event.key === Qt.Key_Up || (plain && text === "k")) move(0, -1)
    else if (event.key === Qt.Key_Down || (plain && text === "j")) move(0, 1)
    else if (event.key === Qt.Key_PageDown) stepCategory(1, true)
    else if (event.key === Qt.Key_PageUp) stepCategory(-1, true)
    else if (event.key === Qt.Key_Home) { zone = 0; pageTo(0) }
    else if (event.key === Qt.Key_End) { zone = 0; pageTo(entries.length - 1) }
    else if (plain && text === "o") settings.toggle()
    else if (plain && text === "w") settings.set({ behindWindows: !settings.behindWindows })
    else if (plain && text === "s" && screenNames.length > 1) toggleSpan()
    else if (plain && text === "r" && screenNames.length > 1 && spanOn) startArrange()
    else if (plain && text === "a") { if (!together) { target = ""; followTarget() } }
    else if (plain && /^[1-9]$/.test(text) && Number(text) <= screenNames.length) pickScreen(screenNames[Number(text) - 1])
    else event.accepted = false
  }

  // What a category holds, in words, for the line under the settings.
  function categoryTip(c) { return c.about + ": " + c.count + (c.count === 1 ? " picture." : " pictures.") }
  readonly property var categoryNow: {
    for (var c of categories) if (c.key === category) return c
    return null
  }

  // What the line under the settings says: the choice under the cursor or the
  // pointer, else the keys.
  property var hovered: null
  readonly property string hint: {
    var at = hovered || (cursorRow ? { row: cursorRow, option: cursorOption } : null)
    if (at && at.row && at.option) {
      var extra = figure(at.row, at.option)
      return at.option.tip + (extra ? " " + extra : "")
    }
    if (zone === -1 && categoryNow) return categoryTip(categoryNow) + " ←→ category · ↓ pictures"
    return "←→ pictures · Enter apply" + (categories.length > 1 ? " · ↑ category" : "")
      + (screenNames.length > 1 && !together ? " · Tab screen" : "") + " · ↓ settings · Esc close"
  }

  OverlayWindow {
    id: window
    shown: root.opened
    WlrLayershell.namespace: "omadrift-picker"

    // Everything is sized from the screen: 1 on a 1440 x 960 desktop.
    readonly property real unit: Math.max(0.62, Math.min(1.3, Math.min(width / 1440, height / 940)))
    function u(v) { return Math.round(v * unit) }
    readonly property real cardW: u(640)
    readonly property real cardH: u(396)
    readonly property real sliceW: u(90)
    readonly property real sliceH: u(360)
    readonly property real sliceStep: u(65)
    readonly property real skew: u(23)
    // The same lean on a category's tab, which is far shorter: steeper, to show.
    readonly property real tabLean: u(11)

    // A click of any button on the desktop around the picker closes it.
    // While arranging it is only done with that.
    MouseArea {
      anchors.fill: parent
      acceptedButtons: Qt.AllButtons
      onClicked: root.arranging ? root.endArrange() : root.dismiss()
    }

    Item {
      id: stage
      anchors.centerIn: parent
      // Arranging, a small panel in the middle: the screen's edges, where
      // the picture has to meet the next screen's, stay in view.
      width: Math.min(window.width - window.u(48), window.u(root.arranging ? 860 : 1320))
      height: layout.height
      focus: true
      Keys.onPressed: function(event) { regain.tries = 0; root.key(event) }
      // The picker can lose the keyboard when a screen's background window
      // comes or goes under it: some compositors hand the keyboard elsewhere
      // when a window of this same shell appears on another screen. The
      // service says when one has (windowChanges). A loss within a few
      // seconds of that is taken back: the window lets go of the keyboard and
      // takes hold again, until it has it. A loss with no such change behind
      // it (something else opened over the picker) is left alone. Keys
      // pressed while the keyboard is away are missed.
      onActiveFocusChanged: {
        if (activeFocus) return
        regain.lostAt = Date.now()
        if (root.opened && !regain.running && regain.ours(regain.changedAt)) regain.release()
      }
      Connections {
        target: root.service
        function onWindowChangesChanged() {
          regain.changedAt = Date.now()
          regain.tries = 0
          if (root.opened && !stage.activeFocus && !regain.running && regain.ours(regain.lostAt)) regain.release()
        }
      }
      Timer {
        id: regain
        // When a background window last came or went, and when the keyboard
        // was last lost.
        property double changedAt: 0
        property double lostAt: 0
        // Re-takes in a row that did not bring the keyboard back.
        property int tries: 0
        property bool letGo: false
        interval: 30
        repeat: true
        function ours(when) { return Date.now() - when < 4000 }
        function release() {
          if (tries >= 8) return
          tries++
          letGo = true
          window.shownKeyboardFocus = WlrKeyboardFocus.None
          interval = 30
          start()
        }
        onTriggered: {
          if (letGo) {
            letGo = false
            window.shownKeyboardFocus = WlrKeyboardFocus.Exclusive
            stage.forceActiveFocus()
            interval = 120   // time for the keyboard to come back before looking
            return
          }
          stop()
          if (!root.opened) return
          if (stage.activeFocus) tries = 0
          else release()
        }
      }
      Component.onCompleted: forceActiveFocus()
      Connections { target: root; function onOpenedChanged() { regain.tries = 0; if (root.opened) stage.forceActiveFocus() } }

      Column {
        id: layout
        width: parent.width
        spacing: window.u(12)

        // ---------- The categories ----------
        // A ribbon of tabs cut as the pictures below are, leaning the same
        // way, and solid, so that they read over any desktop: which pictures
        // the row holds.
        Row {
          id: ribbon
          visible: !root.arranging && root.categories.length > 1
          anchors.horizontalCenter: parent.horizontalCenter
          // Each tab's slant tucks under its neighbour's.
          spacing: window.u(4) - window.tabLean

          Repeater {
            model: root.categories

            Item {
              id: tab
              required property var modelData
              readonly property var tip: ({ row: { key: "category" }, option: { tip: root.categoryTip(modelData) } })
              readonly property bool selected: root.category === modelData.key
              readonly property bool hasCursor: root.zone === -1 && selected
              readonly property real lean: window.tabLean
              width: tabLabel.implicitWidth + 2 * window.u(16) + lean
              height: window.u(34)

              Shape {
                anchors.fill: parent
                antialiasing: true
                preferredRendererType: Shape.CurveRenderer
                ShapePath {
                  fillColor: tab.selected ? Qt.tint(Commons.Color.popups.background, Util.alpha(Commons.Color.accent, 0.3))
                    : Commons.Color.popups.background
                  strokeColor: tab.selected ? Commons.Color.imagePicker.selectedBorder
                    : tabMouse.containsMouse ? Util.alpha(root.foreground, 0.6) : Commons.Color.imagePicker.unselectedBorder
                  strokeWidth: tab.selected ? (tab.hasCursor ? 3 : 2) : 1
                  startX: tab.lean; startY: 0
                  PathLine { x: tab.width; y: 0 }
                  PathLine { x: tab.width - tab.lean; y: tab.height }
                  PathLine { x: 0; y: tab.height }
                  PathLine { x: tab.lean; y: 0 }
                }
              }
              Text {
                id: tabLabel
                anchors.centerIn: parent
                textFormat: Text.PlainText
                text: tab.modelData.label
                color: tab.selected || tabMouse.containsMouse ? root.foreground : Util.alpha(root.foreground, 0.78)
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                font.bold: tab.selected
              }
              MouseArea {
                id: tabMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                  if (root.zone > 0) root.zone = 0
                  root.pickCategory(tab.modelData.key)
                }
                onContainsMouseChanged: {
                  if (containsMouse) root.hovered = tab.tip
                  else if (root.hovered === tab.tip) root.hovered = null
                }
              }
            }
          }
        }

        // ---------- The row of pictures ----------
        Item {
          id: carousel
          visible: !root.arranging
          width: parent.width
          height: window.cardH
          readonly property real middleX: Math.round((width - window.cardW) / 2)
          // How many slices fit on each side.
          readonly property int reach: Math.max(1, Math.ceil(middleX / window.sliceStep) + 1)

          Repeater {
            model: root.entries.length

            Item {
              id: card
              required property int index
              readonly property var item: root.entries[index]
              // How far from the middle, going round: the row has no ends,
              // and as many pictures sit to the left as to the right however
              // few a category has.
              readonly property int offset: Drift.ringOffset(index - root.at, root.entries.length)
              readonly property bool selected: offset === 0
              readonly property bool near: Math.abs(offset) <= carousel.reach
              visible: near
              x: selected ? carousel.middleX
                : offset < 0 ? carousel.middleX + offset * window.sliceStep
                : carousel.middleX + window.cardW + window.sliceStep - window.sliceW + (offset - 1) * window.sliceStep
              width: selected ? window.cardW : window.sliceW
              height: selected ? window.cardH : window.sliceH
              y: selected ? 0 : Math.round((window.cardH - window.sliceH) / 2)
              z: selected ? 100 : 50 - Math.abs(offset)

              // A parallelogram leaning right: its top edge sits `skew` to the right.
              readonly property real lean: window.skew

              Item {
                id: outline
                anchors.fill: parent
                visible: false
                layer.enabled: card.near && root.opened

                Shape {
                  anchors.fill: parent
                  antialiasing: true
                  preferredRendererType: Shape.CurveRenderer
                  ShapePath {
                    fillColor: "white"
                    strokeColor: "transparent"
                    startX: card.lean; startY: 0
                    PathLine { x: card.width; y: 0 }
                    PathLine { x: card.width - card.lean; y: card.height }
                    PathLine { x: 0; y: card.height }
                    PathLine { x: card.lean; y: 0 }
                  }
                }
              }

              Item {
                anchors.fill: parent
                layer.enabled: outline.layer.enabled
                layer.smooth: true
                layer.effect: MultiEffect {
                  maskEnabled: true
                  maskSource: outline
                  maskThresholdMin: 0.3
                  maskSpreadAtMin: 0.3
                }

                Rectangle { anchors.fill: parent; color: Commons.Color.background }

                Picture {
                  anchors.fill: parent
                  entry: card.item
                  // The glow's card shows the image it would be a wash of.
                  glowOf: root.lead ? root.thumbOfImage(root.lead.plan.image) : ""
                  load: card.near && root.opened
                  fitted: card.selected && !!card.item && card.item.whole === true
                  decodeWidth: window.cardW
                  decodeHeight: window.cardH
                }

                // Not fetched yet: say so across the picture.
                Rectangle {
                  visible: card.item && !card.item.here && card.selected
                  anchors.fill: parent
                  color: Util.alpha(Commons.Color.background, 0.55)
                }

                Rectangle {
                  anchors.fill: parent
                  color: Util.alpha(Commons.Color.background, card.selected ? 0 : 0.42)
                }
              }

              Shape {
                anchors.fill: parent
                antialiasing: true
                preferredRendererType: Shape.CurveRenderer
                ShapePath {
                  fillColor: "transparent"
                  strokeColor: card.selected ? Commons.Color.imagePicker.selectedBorder : Commons.Color.imagePicker.unselectedBorder
                  strokeWidth: card.selected ? (root.zone === 0 ? 3 : 2) : 1
                  startX: card.lean; startY: 0
                  PathLine { x: card.width; y: 0 }
                  PathLine { x: card.width - card.lean; y: card.height }
                  PathLine { x: 0; y: card.height }
                  PathLine { x: card.lean; y: 0 }
                }
              }

              MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                  root.zone = 0
                  if (card.selected) root.show(card.item)
                  else root.pageTo(card.index)
                }
              }
            }
          }
        }

        // ---------- What the picture in the middle is ----------
        // On a plate of its own: the desktop behind it may be anything.
        Rectangle {
          id: caption
          visible: !root.arranging
          anchors.horizontalCenter: parent.horizontalCenter
          width: Math.min(parent.width, Math.max(captionTitle.implicitWidth, captionLine.implicitWidth, captionState.implicitWidth) + 2 * window.u(18))
          height: captionColumn.height + 2 * window.u(7)
          color: Util.alpha(Commons.Color.popups.background, 0.82)
          radius: Style.cornerRadius

          MouseArea { anchors.fill: parent }

          Column {
            id: captionColumn
            x: window.u(18)
            y: window.u(7)
            width: parent.width - 2 * x
            spacing: window.u(1)

            Text {
              id: captionTitle
              width: parent.width
              horizontalAlignment: Text.AlignHCenter
              textFormat: Text.PlainText
              text: root.entry ? root.entry.title : ""
              color: Commons.Color.imagePicker.text
              font.family: root.fontFamily
              font.pixelSize: Math.round(Style.font.display * Math.min(1, window.unit + 0.1))
              font.weight: Font.DemiBold
              elide: Text.ElideRight
            }
            Text {
              id: captionLine
              width: parent.width
              horizontalAlignment: Text.AlignHCenter
              textFormat: Text.PlainText
              text: {
                var e = root.entry
                if (!e) return ""
                if (!e.here) return "Not on this machine yet" + (e.download ? " (" + e.download + ")" : "") + ". In a terminal: "
                  + "~/.config/omarchy/plugins/mr-bad-look.omadrift/setup " + e.name
                return e.line + (e.credit ? " · " + e.credit : "")
              }
              color: Commons.Color.imagePicker.text
              opacity: 0.85
              font.family: root.fontFamily
              font.pixelSize: Style.font.subtitle
              // A credit is shown whole, as its publisher asks: on as many lines as it needs.
              wrapMode: Text.WordWrap
            }
            // Whether the screens show it: said plainly, with the button that
            // applies it when they do not. The same height either way.
            Item {
              id: captionState
              width: parent.width
              height: applyButton.height + window.u(5)
              implicitWidth: stateRow.width
              readonly property string where: root.target === "" ? (root.screenNames.length > 1 ? "every screen" : "") : root.target

              Row {
                id: stateRow
                anchors { horizontalCenter: parent.horizontalCenter; verticalCenter: parent.verticalCenter; verticalCenterOffset: window.u(2) }
                spacing: window.u(10)

                Text {
                  anchors.verticalCenter: parent.verticalCenter
                  visible: text !== ""
                  textFormat: Text.PlainText
                  text: !root.entry || !root.entry.here ? ""
                    : root.waiting ? "Preview: not " + (captionState.where ? "on " + captionState.where : "showing") + " yet"
                    : captionState.where ? "Showing on " + captionState.where : "Showing now"
                  color: Commons.Color.imagePicker.text
                  opacity: root.waiting ? 1 : 0.85
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.subtitle
                  font.bold: root.waiting
                }
                // Enter does the same: the label says so.
                Rectangle {
                  id: applyButton
                  anchors.verticalCenter: parent.verticalCenter
                  visible: root.waiting
                  // Out of the row's width when hidden, its height kept.
                  width: visible ? applyText.implicitWidth + 2 * Style.spacing.md : 0
                  height: Style.spacing.controlHeight
                  radius: Style.cornerRadius
                  color: applyMouse.pressed ? Qt.darker(Commons.Color.accent, 1.15)
                    : applyMouse.containsMouse ? Qt.lighter(Commons.Color.accent, 1.12) : Commons.Color.accent
                  scale: applyMouse.pressed ? 0.97 : 1

                  Text {
                    id: applyText
                    anchors.centerIn: parent
                    textFormat: Text.PlainText
                    text: root.applyLabel + " · Enter"
                    color: Commons.Color.background
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    font.bold: true
                  }
                  MouseArea {
                    id: applyMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: { root.zone = 0; root.show(root.entry) }
                  }
                }
              }
            }
          }
        }

        // ---------- The screens, and the settings ----------
        Rectangle {
          id: sheet
          visible: !root.arranging
          anchors.horizontalCenter: parent.horizontalCenter
          width: Math.min(parent.width, window.u(1020))
          height: sheetColumn.height + 2 * window.u(16)
          color: Commons.Color.popups.background
          border.color: Commons.Color.popups.border
          border.width: Math.max(1, Style.normalBorderWidth)
          radius: Style.cornerRadius

          // Clicks on the sheet are not clicks on the desktop.
          MouseArea { anchors.fill: parent }

          Column {
            id: sheetColumn
            x: window.u(16)
            y: window.u(16)
            width: parent.width - 2 * x
            spacing: window.u(12)

            // Every screen in miniature, where it sits on the desk.
            Item {
              id: desk
              width: parent.width
              height: window.u(root.scenes.length > 1 ? 164 : 140)
              readonly property rect bounds: {
                var x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity
                for (var s of root.scenes) {
                  var g = root.deskRect(s)
                  x0 = Math.min(x0, g.x); y0 = Math.min(y0, g.y)
                  x1 = Math.max(x1, g.x + g.width); y1 = Math.max(y1, g.y + g.height)
                }
                return root.scenes.length > 0 ? Qt.rect(x0, y0, x1 - x0, y1 - y0) : Qt.rect(0, 0, 1, 1)
              }
              readonly property real ratio: Math.min((width - window.u(140)) / bounds.width, (height - window.u(18)) / bounds.height)
              readonly property real inset: Math.round((width - bounds.width * ratio) / 2)

              Repeater {
                model: root.scenes

                Item {
                  id: mini
                  required property var modelData
                  readonly property var scene: modelData
                  readonly property bool picked: root.target === scene.name
                  readonly property bool included: root.target === "" || picked
                  // One picture across the screens: they are set together,
                  // and stand edge to edge, each marked as picked.
                  readonly property bool joined: root.together
                  // What it would show: the picture in the middle when this
                  // screen is one the choice is for, else what it shows now.
                  readonly property string shownKey: root.keyOf(scene)
                  readonly property var pending: root.browsing && included && root.entry && root.entry.here && root.entry.key !== shownKey ? root.entry : null
                  readonly property var showing: pending || root.entryOfKey(shownKey) || null
                  readonly property var place: root.deskRect(scene)
                  // One of the screens sharing a picture: it shows its part of
                  // the picture laid over the box around all of them (for a
                  // drifting image, of the part of it the box has in view).
                  readonly property rect box: root.preview.box
                  readonly property bool spanned: root.spanOn && box.width > 0 && root.preview.names.indexOf(scene.name) >= 0
                    && !!showing && (showing.kind === "photo" || showing.kind === "drift")
                  x: desk.inset + Math.round((place.x - desk.bounds.x) * desk.ratio)
                  y: Math.round((place.y - desk.bounds.y) * desk.ratio)
                  width: Math.round(place.width * desk.ratio) - (joined ? 0 : window.u(4))
                  height: Math.round(place.height * desk.ratio) - (joined ? 0 : window.u(4))

                  Rectangle {
                    id: glass
                    anchors.fill: parent
                    color: "black"
                    radius: Style.cornerRadius > 0 ? window.u(4) : 0
                    clip: true

                    Picture {
                      x: mini.spanned ? (mini.box.x - mini.place.x) * desk.ratio : 0
                      y: mini.spanned ? (mini.box.y - mini.place.y) * desk.ratio : 0
                      width: mini.spanned ? mini.box.width * desk.ratio : glass.width
                      height: mini.spanned ? mini.box.height * desk.ratio : glass.height
                      entry: mini.showing
                      glowOf: root.thumbOfImage(mini.scene.plan.image)
                      load: root.opened
                      decodeWidth: window.u(mini.spanned ? 1280 : 640)
                      decodeHeight: window.u(mini.spanned ? 792 : 396)
                      // A drift shows only part of its image: the part in view
                      // now, or the middle at the zoom it would start at.
                      region: !mini.showing || mini.showing.kind !== "drift" ? Qt.rect(0, 0, 1, 1)
                        : mini.spanned ? root.spanRegionFor(mini.showing, mini.pending !== null, root.preview.names, root.tick)
                        : root.regionFor(mini.scene, mini.showing, mini.pending !== null, root.tick)
                      blurred: mini.showing ? mini.showing.kind === "glow" : false
                    }
                    // Omadrift switched off: the screen shows the usual wallpaper.
                    Rectangle {
                      anchors.fill: parent
                      visible: !settings.on
                      color: Util.alpha(Commons.Color.background, 0.6)
                    }
                  }
                  Rectangle {
                    anchors.fill: parent
                    color: "transparent"
                    radius: glass.radius
                    border.width: mini.picked || mini.joined ? 2 : 1
                    border.color: mini.picked || mini.joined ? Commons.Color.accent
                      : Util.alpha(root.foreground, miniMouse.containsMouse ? 0.6 : 0.28)
                  }
                  // The change waiting to be applied: what the miniature
                  // shows is a preview, and says so.
                  Rectangle {
                    visible: mini.pending !== null
                    anchors { right: parent.right; top: parent.top; margins: window.u(4) }
                    width: previewTag.implicitWidth + window.u(8)
                    height: previewTag.implicitHeight + window.u(2)
                    radius: Style.cornerRadius > 0 ? window.u(3) : 0
                    color: Commons.Color.accent
                    Text {
                      id: previewTag
                      anchors.centerIn: parent
                      textFormat: Text.PlainText
                      text: "preview"
                      color: Commons.Color.background
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                      font.bold: true
                    }
                  }
                  MouseArea {
                    id: miniMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: root.scenes.length > 1 && !mini.joined ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onClicked: root.pickScreen(mini.scene.name)
                  }
                  Text {
                    anchors { top: parent.bottom; topMargin: window.u(3); horizontalCenter: parent.horizontalCenter }
                    width: Math.max(parent.width, window.u(150))
                    horizontalAlignment: Text.AlignHCenter
                    textFormat: Text.PlainText
                    text: mini.scene.name + " · " + (!settings.on ? "off" : mini.showing ? mini.showing.title
                      : mini.scene.show === "drift" ? (mini.scene.title || "its own image") : "nothing to show")
                    color: mini.picked || mini.joined ? root.foreground : root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    elide: Text.ElideRight
                  }
                }
              }

              // Which screens a choice is for.
              Text {
                anchors { left: parent.left; top: parent.top }
                textFormat: Text.PlainText
                text: root.scenes.length < 2 ? "This screen" : root.together ? "All screens, as one" : root.target === "" ? "All screens" : "Only " + root.target
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                font.bold: true
              }
              Text {
                visible: root.scenes.length > 1
                anchors { left: parent.left; top: parent.top; topMargin: window.u(20) }
                width: window.u(130)
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                text: !root.spanOn ? (root.target === "" ? "Click a screen to set it on its own." : "Click it again for all.")
                  : (root.wall.members.length < 2 ? "A screen has a picture of its own: apply one to share it."
                     : root.spanEntry === null ? "The soft glow is each screen's own."
                     : "One picture across them.") + " To set one screen, turn Span screens off."
                color: root.reminding ? Commons.Color.accent : root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
            }

            PanelSeparator { foreground: root.foreground }

            // The settings: two columns of rows, each a label and its choices.
            // Unlike a picture, they need no Apply.
            Item {
              width: parent.width
              height: settingsNote.height
              Text {
                id: settingsNote
                textFormat: Text.PlainText
                text: "Settings take effect at once, on " + (root.scenes.length < 2 ? "this screen" : root.target === "" ? "every screen" : root.target) + "."
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
              // What the shell, Omadrift in it, costs right now.
              Text {
                anchors { right: parent.right; left: settingsNote.right; leftMargin: window.u(16) }
                horizontalAlignment: Text.AlignRight
                textFormat: Text.PlainText
                text: root.costLine
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                elide: Text.ElideLeft
              }
            }
            Row {
              id: grid
              width: parent.width
              spacing: window.u(24)
              opacity: 1

              Repeater {
                model: root.columns

                Column {
                  id: gridColumn
                  required property var modelData
                  width: (grid.width - grid.spacing) / 2
                  spacing: window.u(4)

                  Repeater {
                    model: gridColumn.modelData

                    Row {
                      id: line
                      required property int modelData
                      readonly property int rowIndex: modelData
                      readonly property var row: root.rows[rowIndex]
                      spacing: window.u(6)
                      height: Style.spacing.controlHeight

                      Text {
                        width: window.u(58)
                        anchors.verticalCenter: parent.verticalCenter
                        textFormat: Text.PlainText
                        text: line.row.label
                        color: root.foreground
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.body
                        font.bold: true
                      }

                      Repeater {
                        model: line.row.options

                        Button {
                          id: choice
                          required property var modelData
                          required property int index
                          readonly property bool can: root.usable(line.row, modelData)
                          anchors.verticalCenter: parent.verticalCenter
                          text: modelData.label
                          selected: root.isOn(line.row, index) && (line.row.key === "switches" || can)
                          hasCursor: root.zone === line.rowIndex + 1 && root.chip === index
                          bordered: line.row.key === "switches"
                          opacity: can ? 1 : 0.4
                          foreground: root.foreground
                          fontFamily: root.fontFamily
                          fontSize: Style.font.bodySmall
                          horizontalPadding: Style.spacing.md
                          onClicked: {
                            root.zone = line.rowIndex + 1
                            root.chip = index
                            root.choose(line.row, modelData)
                          }
                          onHovered: function(inside) {
                            if (inside) root.hovered = { row: line.row, option: modelData }
                            else if (root.hovered && root.hovered.option === modelData) root.hovered = null
                          }
                        }
                      }

                      // What the setting in use comes to: the travel times.
                      Text {
                        anchors.verticalCenter: parent.verticalCenter
                        leftPadding: window.u(4)
                        textFormat: Text.PlainText
                        text: root.note(line.row)
                        visible: text !== ""
                        color: root.dim
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                      }
                    }
                  }
                }
              }
            }

            Text {
              width: parent.width
              horizontalAlignment: Text.AlignHCenter
              textFormat: Text.PlainText
              text: root.hint
              color: root.hovered || root.cursorRow ? root.foreground : root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              elide: Text.ElideRight
            }
          }
        }

        // ---------- Arranging the screens ----------
        // The wall, as large as the panel allows: the picture across the
        // screens that share it, and every screen where it sits, to be moved
        // and resized. The real screens follow.
        Rectangle {
          id: arrangeSheet
          visible: root.arranging
          anchors.horizontalCenter: parent.horizontalCenter
          width: parent.width
          height: arrangeColumn.height + 2 * window.u(14)
          color: Commons.Color.popups.background
          border.color: Commons.Color.popups.border
          border.width: Math.max(1, Style.normalBorderWidth)
          radius: Style.cornerRadius

          MouseArea { anchors.fill: parent }

          Column {
            id: arrangeColumn
            x: window.u(14)
            y: window.u(14)
            width: parent.width - 2 * x
            spacing: window.u(10)

            Item {
              width: parent.width
              height: arrangeTitle.height
              Text {
                id: arrangeTitle
                textFormat: Text.PlainText
                text: "Arrange screens"
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                font.bold: true
              }
              Text {
                anchors { left: arrangeTitle.right; leftMargin: window.u(12); right: parent.right; baseline: arrangeTitle.baseline }
                textFormat: Text.PlainText
                text: root.guide ? "One pattern across the screens: lines broken at an edge mean a wrong place, unequal squares a wrong size."
                  : root.spanEntry ? "The picture holds still here. Move or resize a screen until it lines up where they meet; leave a gap for the bezels."
                  : root.wall.members.length < 2 ? "No screens share a picture now: show one on all screens to see it line up."
                  : "The soft glow has nothing to line up: show a picture on all screens."
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                elide: Text.ElideRight
              }
            }

            Item {
              id: wallView
              width: parent.width
              // As tall as the part of the wall in view needs, within reason.
              height: Math.max(window.u(200), Math.min(window.u(400), Math.round(width * box.height / box.width)))
              readonly property rect box: root.viewBox
              // Panel pixels to a wall unit, and where the wall's origin falls.
              readonly property real ratio: Math.min(width / box.width, height / box.height)
              readonly property real ox: (width - box.width * ratio) / 2 - box.x * ratio
              readonly property real oy: (height - box.height * ratio) / 2 - box.y * ratio
              readonly property var bounds: root.wall.bounds
              clip: true

              Rectangle { anchors.fill: parent; color: Util.alpha(root.foreground, 0.06); radius: Style.cornerRadius > 0 ? window.u(4) : 0 }

              // The whole picture, faint: what falls between and around the screens.
              Picture {
                visible: root.arranging && wallView.bounds !== null && root.spanEntry !== null
                x: wallView.bounds ? wallView.ox + wallView.bounds.x * wallView.ratio : 0
                y: wallView.bounds ? wallView.oy + wallView.bounds.y * wallView.ratio : 0
                width: wallView.bounds ? wallView.bounds.width * wallView.ratio : 0
                height: wallView.bounds ? wallView.bounds.height * wallView.ratio : 0
                entry: root.spanEntry
                region: root.spanRegion
                load: root.arranging
                decodeWidth: window.u(1280)
                decodeHeight: window.u(792)
                opacity: 0.28
              }

              Repeater {
                model: root.arranging ? root.scenes : []

                Item {
                  id: slab
                  required property var modelData
                  readonly property string name: modelData.name
                  readonly property var place: root.wall.rects[name] || ({ x: 0, y: 0, width: 1, height: 1, scale: 1, member: false })
                  readonly property bool picked: root.moving === name
                  x: wallView.ox + place.x * wallView.ratio
                  y: wallView.oy + place.y * wallView.ratio
                  width: place.width * wallView.ratio
                  height: place.height * wallView.ratio
                  z: picked ? 2 : 1

                  Rectangle {
                    anchors.fill: parent
                    color: slab.place.member ? "black" : Util.alpha(Commons.Color.background, 0.8)
                    clip: true

                    Picture {
                      visible: slab.place.member && wallView.bounds !== null && root.spanEntry !== null
                      x: wallView.bounds ? (wallView.bounds.x - slab.place.x) * wallView.ratio : 0
                      y: wallView.bounds ? (wallView.bounds.y - slab.place.y) * wallView.ratio : 0
                      width: wallView.bounds ? wallView.bounds.width * wallView.ratio : 0
                      height: wallView.bounds ? wallView.bounds.height * wallView.ratio : 0
                      entry: root.spanEntry
                      region: root.spanRegion
                      load: root.arranging
                      decodeWidth: window.u(1280)
                      decodeHeight: window.u(792)
                    }
                  }
                  Rectangle {
                    anchors.fill: parent
                    color: "transparent"
                    border.width: slab.picked ? 2 : 1
                    border.color: slab.picked ? Commons.Color.accent : Util.alpha(root.foreground, slabMouse.containsMouse ? 0.7 : 0.4)
                  }
                  Rectangle {
                    x: window.u(4)
                    y: window.u(4)
                    width: slabLabel.implicitWidth + window.u(8)
                    height: slabLabel.implicitHeight + window.u(4)
                    radius: Style.cornerRadius > 0 ? window.u(3) : 0
                    color: Util.alpha(Commons.Color.popups.background, 0.8)
                    Text {
                      id: slabLabel
                      anchors.centerIn: parent
                      textFormat: Text.PlainText
                      text: (root.screenNames.indexOf(slab.name) + 1) + " · " + slab.name + (slab.place.member ? "" : " · own picture")
                      color: slab.picked ? root.foreground : root.dim
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                    }
                  }
                  MouseArea {
                    id: slabMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor
                    // Where the drag began, in the view, and the screen's place then.
                    property point from
                    property point start
                    onPressed: function(mouse) {
                      root.moving = slab.name
                      from = mapToItem(wallView, mouse.x, mouse.y)
                      start = Qt.point(slab.place.x, slab.place.y)
                    }
                    onPositionChanged: function(mouse) {
                      if (!pressed) return
                      var now = mapToItem(wallView, mouse.x, mouse.y)
                      var x = start.x + (now.x - from.x) / wallView.ratio, y = start.y + (now.y - from.y) / wallView.ratio
                      // Comes to rest against a neighbour's edge or level with it; Shift moves it freely.
                      var reach = mouse.modifiers & Qt.ShiftModifier ? 0 : 7 / wallView.ratio
                      root.place(slab.name, Drift.wallSnap(root.wall.rects, slab.name, x, y, reach))
                    }
                    onReleased: { saveSoon.stop(); root.saveTrial() }
                    onWheel: function(wheel) {
                      root.moving = slab.name
                      root.resize(slab.name, wheel.angleDelta.y / 120 * (wheel.modifiers & Qt.ShiftModifier ? 0.02 : 0.005))
                    }
                  }
                }
              }
            }

            Item {
              width: parent.width
              height: Style.spacing.controlHeight

              Text {
                anchors { left: parent.left; right: arrangeButtons.left; rightMargin: window.u(10); verticalCenter: parent.verticalCenter }
                textFormat: Text.PlainText
                text: {
                  var r = root.wall.rects[root.moving]
                  if (!r) return ""
                  return root.moving + " · at " + Math.round(r.x * 10) / 10 + ", " + Math.round(r.y * 10) / 10
                    + " · size " + Math.round(r.scale * 1000) / 10 + "%"
                }
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                elide: Text.ElideRight
              }
              Row {
                id: arrangeButtons
                anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                spacing: window.u(6)
                Button {
                  text: "Guide"
                  bordered: true
                  selected: root.guide
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  fontSize: Style.font.bodySmall
                  horizontalPadding: Style.spacing.md
                  onClicked: root.guide = !root.guide
                }
                Button {
                  text: "Reset"
                  bordered: true
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  fontSize: Style.font.bodySmall
                  horizontalPadding: Style.spacing.md
                  onClicked: root.resetArrange()
                }
                Button {
                  text: "Done"
                  bordered: true
                  selected: true
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  fontSize: Style.font.bodySmall
                  horizontalPadding: Style.spacing.md
                  onClicked: root.endArrange()
                }
              }
            }

            Text {
              width: parent.width
              horizontalAlignment: Text.AlignHCenter
              textFormat: Text.PlainText
              text: root.arrangeHint
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              elide: Text.ElideRight
            }
          }
        }
      }
    }
  }

  // The miniatures of drifting screens follow the view; looked at once a
  // second while the picker is open.
  property int tick: 0
  Timer { interval: 1000; repeat: true; running: root.opened; onTriggered: root.tick++ }

  function thumbOfImage(name) {
    if (!service) return ""
    for (var image of service.images) if (image.name === name) return image.thumbPath
    return ""
  }
  // The part of a drift image's picture a screen shows, as shares of the
  // picture (which is the part of the image the view travels over).
  function regionFor(scene, e, pending, tick) {
    if (!pending) {
      var now = scene.lookingAt()
      if (now) return Qt.rect(now.x, now.y, now.width, now.height)
    }
    var content = pending ? e.content : (scene.content && scene.content.width > 0 ? scene.content : scene.info)
    var zoom = pending ? e.zoom : scene.zoom
    if (!content || !(content.width > 0)) return Qt.rect(0.3, 0.3, 0.4, 0.4)
    var w = Math.min(1, scene.screenW / (content.width * zoom)), h = Math.min(1, scene.screenH / (content.height * zoom))
    return Qt.rect((1 - w) / 2, (1 - h) / 2, w, h)
  }

  // An entry's picture, cropped to fill: all of it, or a part (`region`, as
  // shares of the picture), or blurred and dimmed for the glow.
  component Picture: Item {
    id: pic
    property var entry: null
    property string glowOf: ""
    property bool load: true
    property real decodeWidth: 640
    property real decodeHeight: 396
    property rect region: Qt.rect(0, 0, 1, 1)
    property bool blurred: entry ? entry.kind === "glow" : false
    // All of the picture on black, as a screen shows a still marked so.
    property bool fitted: entry ? entry.whole === true : false
    readonly property string path: !entry ? "" : entry.kind === "glow" ? glowOf : entry.thumb
    clip: true

    Rectangle { anchors.fill: parent; color: "black"; visible: pic.fitted }

    Image {
      id: image
      readonly property bool whole: pic.region.width >= 1 && pic.region.height >= 1
      width: whole ? pic.width : pic.width / pic.region.width
      height: whole ? pic.height : pic.height / pic.region.height
      x: whole ? 0 : -pic.region.x * width
      y: whole ? 0 : -pic.region.y * height
      source: pic.load && pic.path !== "" ? Util.fileUrl(pic.path) : ""
      // A part of the picture, enlarged, needs all of the file's pixels.
      sourceSize: whole ? Qt.size(Math.ceil(pic.decodeWidth * Screen.devicePixelRatio), Math.ceil(pic.decodeHeight * Screen.devicePixelRatio)) : undefined
      fillMode: pic.fitted ? Image.PreserveAspectFit : Image.PreserveAspectCrop
      asynchronous: true
      cache: true
      smooth: true
      opacity: status === Image.Ready ? 1 : 0
      layer.enabled: pic.blurred
      layer.smooth: true
      layer.effect: MultiEffect {
        blurEnabled: true
        blur: 1
        blurMax: 48
        brightness: -0.1
        saturation: 0.1
      }
    }
  }
}
