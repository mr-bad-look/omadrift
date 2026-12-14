import QtQuick
import QtQuick.Effects
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons
import "Drift.js" as Drift

// A desktop background that glides very slowly across an image far larger
// than the screen. The image is a Deep Zoom tile pyramid (see make-tiles), and
// only the tiles under the screen are ever decoded: a screen's worth plus one
// row and column, about 35 MB on a 2880x1920 panel, whatever the image's size.
//
// The tiles are drawn once, pixel for pixel, into an offscreen texture, and a
// single shader pass (drift.frag) samples it at the view's position: by
// fractions of a pixel, filtered in linear light so small stars don't pulse
// as they glide, and the tile seams never show. That pass is the only thing
// drawn per redraw, in step with the display's frames and as often as the
// quality preset asks; the tiles themselves are redrawn only when a new row
// or column scrolls in, every few minutes.
//
// Depth (make-layers): the image split into a nebula and bands of stars at
// their real distances, each with its own tiles and texture. The pan is taken
// as the camera travelling sideways, and each band slides against the nebula
// at its real rate (see Drift.js), wrapping around the image; the shader adds
// them back together. The same pass can deepen the blacks with a curve that
// leaves highlights and hue alone.
//
// It moves only while you can see it: when a window covers the workspace the
// view holds still and costs nothing, and carries on from the same spot when
// the desktop shows again. Its place is saved, so a restart picks it up too.
//
// It draws on the background layer above the stock wallpaper and lets clicks
// through to it, so the stock double-click picker still works, the lock screen
// keeps the still, and turning this off reveals the still again.
Item {
  id: root

  // Injected by omarchy-shell.
  property var shell: null

  readonly property string home: Quickshell.env("HOME")
  readonly property string configPath: home + "/.config/omadrift/config.json"

  // The settings file, re-read on every change. A read that finds it empty or
  // half-written (caught mid-save) keeps the settings already in use.
  WatchedFile { id: configFile; path: root.configPath }
  property var config: ({})
  Connections { target: configFile; function onTextChanged() { root.loadConfig() } }

  // Settings, each optional in config.json.
  // Off hides the drift and frees its tiles; the stock still shows again.
  readonly property bool switchedOn: config.enabled !== false
  // Switched off, the windows hide first, picture intact, so the compositor
  // fades the picture itself away; they and their tiles go a moment later.
  property bool lingering: false
  readonly property bool present: switchedOn || lingering
  onSwitchedOnChanged: {
    if (switchedOn) { lingering = false; release.stop() }
    else { lingering = true; release.restart() }
  }
  Timer { id: release; interval: 700; onTriggered: root.lingering = false }
  // A video wallpaper playing underneath can't be seen, so it is paused
  // (owe pause) while the drift shows, and set going again after.
  readonly property bool pauseVideo: config.pauseVideoWallpaper !== false
  // Keep moving behind windows too, where it is mostly hidden but still costs
  // a full redraw every frame.
  readonly property bool behindWindows: config.behindWindows === true

  // Omadrift's own folder: the tiles of the images it knows by name, and the
  // still pictures (photos/, listed in photos/index.json; `setup` fetches them).
  readonly property string share: home + "/.local/share/omadrift/"
  readonly property var screenNames: Quickshell.screens.map(function(s) { return s.name })
  WatchedFile { id: photosFile; path: root.share + "photos/index.json" }
  readonly property var photos: {
    try { return Drift.photoList(JSON.parse(photosFile.text || "null")) } catch (e) { return [] }
  }
  function photoNamed(name) {
    for (var p of photos) if (p.name === name) return p
    return null
  }

  // The images Omadrift knows by name (images/index.json, beside this file),
  // for the picker: what each is, whether its tiles are on this machine and
  // whether its depth layers are.
  readonly property string pluginDir: String(Qt.resolvedUrl(".")).replace(/^file:\/\//, "")
  WatchedFile { id: catalogueFile; path: root.pluginDir + "images/index.json" }
  readonly property var catalogue: {
    try { return Drift.imageList(JSON.parse(catalogueFile.text || "null")) } catch (e) { return [] }
  }
  property int imagesChecked: 0
  Instantiator {
    id: imageFiles
    model: root.catalogue
    delegate: QtObject {
      required property var modelData
      readonly property WatchedFile dzi: WatchedFile { path: root.share + modelData.name + ".dzi" }
      readonly property WatchedFile depth: WatchedFile { path: root.share + modelData.name + "-depth.json" }
      readonly property WatchedFile sidecar: WatchedFile { path: root.share + modelData.name + ".drift.json" }
      readonly property var size: Drift.parseDzi(dzi.text)
      readonly property bool here: size !== null
      // The part of the image the view travels over, in its own pixels.
      readonly property var content: {
        try {
          var c = JSON.parse(sidecar.text || "{}").content
          if (c && c.width > 0 && c.height > 0) return { width: Number(c.width), height: Number(c.height) }
        } catch (e) {}
        return size ? { width: size.width, height: size.height } : null
      }
      readonly property bool layers: here && depth.text.trim() !== ""
    }
    onObjectAdded: root.imagesChecked++
    onObjectRemoved: root.imagesChecked++
  }
  readonly property var images: {
    var out = [], n = root.imagesChecked
    for (var i = 0; i < imageFiles.count; i++) {
      var f = imageFiles.objectAt(i)
      if (!f) continue
      var entry = Object.assign({}, f.modelData)
      entry.here = f.here
      entry.layers = f.layers
      entry.content = f.content
      entry.thumbPath = entry.thumb !== "" ? root.pluginDir + "images/" + entry.thumb : ""
      out.push(entry)
    }
    return out
  }
  // Tiles fetched since the shell started are not watched yet: look again.
  function lookForImages() {
    for (var i = 0; i < imageFiles.count; i++) {
      var f = imageFiles.objectAt(i)
      if (f && !f.here) { f.dzi.reread(); f.depth.reread(); f.sidecar.reread() }
    }
    if (root.photos.length === 0) photosFile.reread()
  }

  // Every connected screen's scene (below), for the picker.
  readonly property var sceneList: scenes.instances

  // One picture across several screens ("span": true, see Drift.wall). Every
  // screen has a rectangle on a shared wall: where the compositor has it,
  // scaled by its physical size where Hyprland knows the panel's, then
  // whatever was arranged by hand ("wall" in the settings).
  // How large a screen is: the panel's millimetres as Hyprland reports them
  // (turned with the screen), and the millimetres one logical pixel measures,
  // 0 unless the figures are believable: both ways agreeing, a pixel between
  // a twentieth of a millimetre and two. Qt's own figure is passed on in the
  // status only; where a screen gives no size it is 100 to the inch.
  function physicalOf(screen) {
    var monitor = Hyprland.monitorFor(screen), ipc = monitor ? monitor.lastIpcObject : null
    var w = ipc && ipc.physicalWidth > 0 ? Number(ipc.physicalWidth) : 0
    var h = ipc && ipc.physicalHeight > 0 ? Number(ipc.physicalHeight) : 0
    if (ipc && Number(ipc.transform) % 2 === 1) { var turned = w; w = h; h = turned }
    var across = w > 0 && screen.width > 0 ? w / screen.width : 0, down = h > 0 && screen.height > 0 ? h / screen.height : 0
    var believable = across > 0.05 && across < 2 && down > 0.05 && down < 2 && Math.abs(across - down) < 0.1 * across
    return { mm: w > 0 && h > 0 ? [w, h] : null, mmPerPixel: believable ? (across + down) / 2 : 0,
             qtPixelsPerMm: Math.round(screen.physicalPixelDensity * 1000) / 1000 }
  }
  readonly property var wallScreens: Quickshell.screens.map(function(screen) {
    return { name: screen.name, x: screen.x, y: screen.y, width: screen.width, height: screen.height,
             mm: root.physicalOf(screen).mmPerPixel }
  })
  readonly property var wallSaved: Drift.wall(root.config, root.wallScreens)
  // An arrangement being tried in the picker ({ name: { x, y, scale } } for
  // every screen): the screens follow it at once, and nothing is written
  // until the picker saves it.
  property var wallDraft: null
  readonly property var wallNow: wallDraft ? Drift.wall(Drift.withWall(root.config, "", wallDraft), root.wallScreens) : wallSaved
  // The size a spanned still is decoded for, in screen pixels: the box it
  // fills at the finest of the spanned screens, and the same on all of them.
  // Qt crops a picture to whole pixels of its decoded copy, so copies of
  // different sizes would sit a fraction of a pixel apart at the seams. From
  // the saved arrangement, so that trying one doesn't decode at every step.
  readonly property size spanDecode: {
    var wall = root.wallSaved, finest = 0
    if (!wall.bounds) return Qt.size(0, 0)
    for (var screen of Quickshell.screens) {
      var r = wall.rects[screen.name]
      if (r && r.member) finest = Math.max(finest, (screen.devicePixelRatio > 0 ? screen.devicePixelRatio : 1) / r.scale)
    }
    return Qt.size(Math.ceil(wall.bounds.width * finest), Math.ceil(wall.bounds.height * finest))
  }
  // Where every screen would sit with nothing arranged by hand.
  function wallDefaults() { return Drift.wallDefaults(root.wallScreens) }

  // A drifting image across the same screens (Drift.spanDrift): one camera,
  // and each screen shows its part of the view. Zoom, speed, depth and
  // quality are then the shared settings; the sharpest screen draws its level
  // pixel for pixel and the others draw theirs a little smaller to match.
  readonly property var sharedPlan: Drift.screenPlan(root.config, "", root.screenNames)
  readonly property var spanScreens: Quickshell.screens.map(function(screen) {
    return { name: screen.name, dpr: screen.devicePixelRatio > 0 ? screen.devicePixelRatio : 1, width: screen.width, height: screen.height }
  })
  function sceneNamed(name) {
    for (var scene of scenes.instances) if (scene.name === name) return scene
    return null
  }
  function spanPlanFor(config, wall) {
    if (wall.members.length < 2 || Drift.screenPlan(config, "", root.screenNames).show !== "drift") return null
    // Every member shows the shared image, so any of them knows it.
    var first = root.sceneNamed(wall.members[0])
    if (!first || !first.info) return null
    var shared = Drift.screenPlan(config, "", root.screenNames)
    // The depth as a screen takes it (see a scene's `depth`).
    var depth = shared.depth === undefined ? 1 : !(shared.depth > 0) ? 0 : shared.depth > 4 ? 1.5 : Number(shared.depth)
    var plan = Drift.spanDrift({ info: first.info, content: first.content, maxZoom: first.maxZoom,
                                 topRate: first.topRate, reliefRate: first.reliefRate, depth: depth },
                               shared.zoom, wall, root.spanScreens)
    // The image it is a plan of: a screen follows it only while it shows that one.
    if (plan) plan.source = first.source
    return plan
  }
  // The plan as the settings, the arrangement and the screens connected have
  // it, and the one in use. They part for a moment when a change would have a
  // screen reload its tiles (another level, more or fewer of them: an
  // arrangement tried in the picker, a screen plugged in or out): the screens
  // first keep a copy of what they show, as for a change of settings (take).
  readonly property var spanWanted: spanPlanFor(root.config, root.wallNow)
  property var spanPlan: null
  property bool planWaits: false
  property bool applying: false
  onSpanWantedChanged: {
    // With a change being applied, or waiting for its copies, it goes with that.
    if (root.applying || root.awaitingCopies > 0) return
    if (!root.switchedOn || Drift.spanKey(root.spanWanted) === Drift.spanKey(root.spanPlan)) { root.spanPlan = root.spanWanted; return }
    root.planWaits = true
    root.holdRequested()
    if (root.awaitingCopies > 0) { applyTimer.restart(); return }
    root.applyPending()
  }
  // The part of the image the spanned screens show between them now (the box
  // they fill), as shares of the part the view travels over; null when no
  // drifting image is spanned or none of them shows it yet. For the picker.
  function spanLooking() {
    var plan = root.spanPlan
    if (!plan) return null
    for (var name in plan.screens) {
      var scene = root.sceneNamed(name), at = scene ? scene.lookingAt() : null
      if (!at || !scene.area) continue
      // From this screen's own level to the sharpest screen's.
      var mine = plan.screens[name]
      var x = (at.x * scene.area.width + scene.area.x) / mine.unit - mine.offX
      var y = (at.y * scene.area.height + scene.area.y) / mine.unit - mine.offY
      return { x: (x - plan.area.x) / plan.area.width, y: (y - plan.area.y) / plan.area.height,
               width: plan.boxW / plan.area.width, height: plan.boxH / plan.area.height }
    }
    return null
  }
  // What decides the tiles the spanned screens would have in view with these
  // settings (Drift.spanKey). A change of it reloads them (see take()).
  function spanKey(config) {
    var wall = Drift.wall(root.wallDraft ? Drift.withWall(config, "", root.wallDraft) : config, root.wallScreens)
    return Drift.spanKey(root.spanPlanFor(config, wall))
  }
  // The spanned screens' one clock (Drift.clockAdvance), under its own name
  // among the saved ones. Any of them brings it up to the moment as it
  // redraws; it moves while any of them has its desktop in view.
  readonly property string spanName: "*span"
  readonly property real spanPhase: Drift.phaseFor(spanName)
  readonly property real spanSpeed: typeof sharedPlan.speed === "number" && sharedPlan.speed >= 0 ? Math.min(sharedPlan.speed, 600) : 2
  readonly property bool spanMoving: {
    if (root.held || root.spanPlan === null) return false
    for (var scene of scenes.instances) if (scene.driftWouldMove) return true
    return false
  }
  // Kept out of the bindings' sight: it changes on every redraw.
  readonly property var spanState: ({ clock: null })
  // Still easing to a stop: the screens keep redrawing meanwhile.
  property bool spanEasing: false
  function spanAdvance(now) {
    var clock = root.spanState.clock
    if (!clock) {
      var saved = root.clockFor(root.spanName)
      clock = { t: saved.t, s: saved.s, ramp: 0, at: now, moving: root.spanMoving }
    }
    clock = Drift.clockAdvance(clock, now, root.spanSpeed)
    root.spanState.clock = clock
    if ((clock.ramp > 0) !== root.spanEasing) root.spanEasing = clock.ramp > 0
    return clock
  }
  function saveSpanClock() {
    var clock = root.spanState.clock
    if (clock && root.clocksLoaded) root.saveClock(root.spanName, clock.t, clock.s)
  }
  onSpanMovingChanged: {
    // Up to now it went the old way; from now, the new.
    var clock = root.spanAdvance(Date.now())
    clock.moving = root.spanMoving
    if (!root.spanMoving) spanRest.restart()
  }
  // Told to stop, it has come to rest by now, whether or not a screen was
  // there to draw it: note where.
  Timer { id: spanRest; interval: 2200; onTriggered: { root.spanAdvance(Date.now()); root.saveSpanClock() } }
  Timer { interval: 60000; running: root.spanMoving; repeat: true; onTriggered: root.saveSpanClock() }

  // The graphics memory of a window that has gone (a drift given up for a
  // still, Omadrift switched off) is not given back at once: measured on
  // Intel's driver, well over a gigabyte stays with the shell until it next
  // draws a new window of any kind, which on a desktop at rest may be a long
  // while. So one is drawn: a few pixels in a corner, all but clear, for a
  // moment once the going is over, and once more a little later (the first
  // can come before everything has been let go).
  function tidySoon() { tidyLeft = 2; tidy.interval = 3000; tidy.restart() }
  property bool tidying: false
  property int tidyLeft: 0
  Timer { id: tidy; onTriggered: { root.tidyLeft -= 1; root.tidying = true; tidyOver.restart() } }
  Timer {
    id: tidyOver
    interval: 1500
    onTriggered: { root.tidying = false; if (root.tidyLeft > 0) { tidy.interval = 8000; tidy.restart() } }
  }
  Variants {
    model: root.tidying && Quickshell.screens.length > 0 ? [Quickshell.screens[0]] : []

    PanelWindow {
      required property var modelData
      screen: modelData
      anchors { top: true; left: true }
      implicitWidth: 8
      implicitHeight: 8
      exclusionMode: ExclusionMode.Ignore
      color: "transparent"
      WlrLayershell.namespace: "omadrift-tidy"
      WlrLayershell.layer: WlrLayer.Background
      WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
      mask: Region {}
      // Drawn, a few frames' worth: a window that never draws frees nothing.
      Rectangle {
        anchors.fill: parent
        color: "black"
        opacity: 0.01
        NumberAnimation on opacity { from: 0.01; to: 0.02; duration: 1200; running: true }
      }
    }
  }

  // Held still: for now (drift pause, until the shell restarts) or for good
  // ("paused": true in the settings).
  property bool paused: false
  readonly property bool held: paused || config.paused === true || arranging

  // The picker's Arrange is open: every drift rests meanwhile, so that the
  // picture can be judged where the screens meet, and goes on from where it
  // was after. With `guide`, the spanned screens draw the alignment guide
  // over their pictures (WallGuide). Both are the picker's to set and clear.
  property bool arranging: false
  property bool guide: false
  onArrangingChanged: {
    if (arranging) { dropDraft.stop(); return }
    guide = false
    dropDraft.restart()
  }
  // The picker takes its trial back itself once the saved arrangement is in;
  // should it not get to (closed, reloaded), it is dropped here.
  Timer { id: dropDraft; interval: 2500; onTriggered: if (!root.arranging) root.wallDraft = null }

  // The stock video wallpaper (OWE), if there is one, keeps decoding under
  // the drift where nobody can see it. Pause it while a drift panel shows,
  // unless it was paused by hand already; a marker file remembers that the
  // pause is ours, so only that one is ever undone, also after a restart.
  // Only once every screen is covered, by a drift or a still: on a screen
  // left to the usual wallpaper, a video one should keep playing.
  property int shownPanels: 0
  property int shownStills: 0
  // Counts every time a screen's drift or still window comes into view or
  // leaves it. The picker watches it: a compositor may hand the keyboard
  // elsewhere at that moment, and the picker then takes it back.
  property int windowChanges: 0
  readonly property bool hidingStock: switchedOn && shownPanels + shownStills > 0
    && shownPanels + shownStills >= Quickshell.screens.length
  readonly property string videoMarker: home + "/.local/state/omadrift-owe-paused"
  function syncVideo() {
    var pause = 'command -v owe >/dev/null 2>&1 || exit 0; [ -e "$1" ] && exit 0; '
      + 'owe status 2>/dev/null | grep -q \'"manual_pause":true\' && exit 0; owe pause >/dev/null 2>&1 && : > "$1"'
    var resume = '[ -e "$1" ] || exit 0; rm -f -- "$1"; owe resume >/dev/null 2>&1'
    Util.execArgv(["sh", "-c", hidingStock && pauseVideo ? pause : resume, "sh", videoMarker])
  }
  onHidingStockChanged: syncVideo()
  onPauseVideoChanged: syncVideo()

  // Seconds of drifting done so far, per screen. The path is a function of
  // this, so it resumes exactly where it stopped.
  readonly property string clockPath: home + "/.local/state/omadrift-clock.json"
  property var clocks: ({})
  property bool clocksLoaded: false
  FileView {
    id: clockFile
    path: root.clockPath
    blockAllReads: true
    printErrors: false
  }
  Component.onCompleted: {
    root.loadConfig()
    try {
      var saved = JSON.parse(clockFile.text() || "{}")
      if (saved && typeof saved === "object") root.clocks = saved
    } catch (e) {}
    root.clocksLoaded = true
    root.syncVideo()
  }
  // Per screen: t, seconds of motion (the depth loop and dolly follow it),
  // and s, how far the pan has gone. Older saves kept only seconds; the pan
  // is then taken to have gone at the usual speed.
  function clockFor(name) {
    var c = root.clocks[name]
    var ok = function(v) { return Number(v) >= 0 && isFinite(v) ? Number(v) : 0 }
    if (c && typeof c === "object") return { t: ok(c.t), s: ok(c.s) }
    return { t: ok(c), s: ok(c) * 2 }
  }
  function saveClock(name, t, s) {
    var next = Object.assign({}, root.clocks)
    next[name] = { t: Math.round(t * 1000) / 1000, s: Math.round(s * 1000) / 1000 }
    root.clocks = next
    clockFile.setText(JSON.stringify(next) + "\n")
  }

  function loadConfig() {
    var text = String(configFile.text || "")
    if (text.trim() === "") return
    try {
      var parsed = JSON.parse(text)
      if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) root.take(parsed)
    } catch (e) {
      console.warn("omadrift: keeping the last good settings; " + root.configPath + " does not parse: " + e)
    }
  }

  // A change of image, zoom, or depth on or off reloads every tile in view,
  // and the screen would show black until they decode. So each panel first
  // keeps a copy of what it is showing (its holdover), the change is applied
  // once the copies are taken, and each copy fades away when the new tiles
  // are in.
  property var pendingConfig: null
  property int awaitingCopies: 0
  signal holdRequested()
  signal configApplied()
  function take(parsed) {
    // A second change while the copies are being taken waits with the first;
    // applied now, the copies would be of the tiles half gone.
    if (root.awaitingCopies > 0) { root.pendingConfig = parsed; return }
    var reload = root.switchedOn && parsed.enabled !== false
      && (Drift.reloadKey(parsed, root.screenNames) !== Drift.reloadKey(root.config, root.screenNames)
          || root.spanKey(parsed) !== Drift.spanKey(root.spanPlan))
    root.pendingConfig = parsed
    if (reload) {
      root.awaitingCopies = 0
      root.holdRequested()
      if (root.awaitingCopies > 0) { applyTimer.restart(); return }
    }
    root.applyPending()
  }
  function copyTaken() {
    if (root.awaitingCopies > 0 && --root.awaitingCopies === 0) root.applyPending()
  }
  function applyPending() {
    applyTimer.stop()
    root.awaitingCopies = 0
    if (root.pendingConfig === null && !root.planWaits) return
    // The settings and the plan they come to, as one change.
    root.applying = true
    if (root.pendingConfig !== null) {
      root.config = root.pendingConfig
      root.pendingConfig = null
    }
    root.spanPlan = root.spanWanted
    root.planWaits = false
    root.applying = false
    root.configApplied()
  }
  // The picker tries an arrangement (every screen's { x, y, scale }, or null
  // to stop trying): the screens follow at once (a drifting image by way of
  // its plan, see spanWanted).
  function tryWall(draft) { root.wallDraft = draft }
  // A panel that isn't being drawn (hidden behind a fullscreen window, say)
  // never reports its copy; don't wait for it.
  Timer { id: applyTimer; interval: 200; onTriggered: root.applyPending() }

  function expandHome(path) {
    return String(path).replace(/^~(?=\/)/, root.home)
  }


  // The picker, by the name the menu it replaced had: key bindings made for
  // the menu (`omarchy-shell omadrift.menu toggle`) still open it.
  function picker(action) {
    if (root.shell && typeof root.shell[action] === "function") root.shell[action]("mr-bad-look.omadrift", "{}")
  }
  ShellIpc {
    target: "omadrift.menu"
    function toggle(): void { root.picker("toggle") }
    function open(): void { root.picker("summon") }
    function close(): void { root.picker("hide") }
  }

  ShellIpc {
    target: "omadrift"

    function pause(): void { root.paused = true }
    function resume(): void { root.paused = false }
    function toggle(): void { root.paused = !root.paused }

    // What every screen is doing (monitors), and, as before there was more
    // than one image, the first drifting screen's figures at the top with
    // the drifting screens' own under "screens".
    function status(): string {
      // Photos fetched after the shell started (setup) are found here.
      if (root.photos.length === 0) photosFile.reread()
      var monitors = [], screens = [], first = null
      for (var scene of scenes.instances) {
        var m = scene.report()
        monitors.push(m)
        if (m.drift) screens.push(m.drift)
        if (first === null && m.show === "drift") first = m
      }
      if (first === null && monitors.length > 0) first = monitors[0]
      var out = {}
      if (first) for (var k of ["source", "image", "title", "credit", "valid", "level", "levelSize", "area", "zoom", "minZoom", "maxZoom",
                                "speed", "quality", "depth", "layersAvailable", "planes", "relief", "dust", "layered", "blacks"]) out[k] = first[k]
      out.on = root.switchedOn
      out.paused = root.held
      out.behindWindows = root.behindWindows
      out.videoPaused = root.hidingStock && root.pauseVideo
      out.photos = root.photos.map(function(p) { return { name: p.name, title: p.title, credit: p.credit, group: p.group, file: p.file, thumb: p.thumb } })
      out.share = root.share
      out.images = root.images.map(function(i) { return { name: i.name, title: i.title, telescope: i.telescope, here: i.here, layers: i.layers } })
      // One picture across several screens: who shares it and the box it fills.
      out.span = { on: root.config.span === true, members: root.wallNow.members, bounds: root.wallNow.bounds, trying: root.wallDraft !== null, arranging: root.arranging, guide: root.guide,
                   decode: [root.spanDecode.width, root.spanDecode.height] }
      // A drifting image across them: the sharpest screen and its zoom, the
      // box in its level's pixels, and the one clock.
      var plan = root.spanPlan, clock = root.spanState.clock
      out.span.drift = plan ? { lead: plan.lead, zoom: plan.zoom, minZoom: plan.minZoom, maxZoom: plan.maxZoom, level: plan.level,
                                box: [plan.boxW, plan.boxH], area: plan.area, moving: root.spanMoving, speed: root.spanSpeed,
                                seconds: clock ? Math.round(clock.t * 1000) / 1000 : null,
                                distance: clock ? Math.round(clock.s * 1000) / 1000 : null,
                                pace: clock ? Math.round(Drift.ease(clock.ramp) * 1000) / 1000 : 0 } : null
      out.monitors = monitors
      out.screens = screens
      return JSON.stringify(out)
    }
  }

  // The drift and the stock wallpaper share the background layer, and
  // whichever was mapped last draws on top. Omarchy re-maps the stock one
  // around videos and intros, so the drift's layer is pinned in front (in
  // Hyprland a lower order is nearer the front). The rule is given to the
  // running Hyprland, before the drift's windows exist and again whenever
  // Hyprland re-reads its config, which forgets it; nothing is written to the
  // user's Hyprland config.
  property bool ruleSet: false
  Process {
    id: layerRule
    command: ["hyprctl", "eval",
      'hl.layer_rule({ match = { namespace = "omadrift" }, order = -1, animation = "fade" })']
    running: true
    onExited: root.ruleSet = true
  }
  // If hyprctl can't be run at all, carry on without the rule.
  Timer { interval: 1500; running: !root.ruleSet; onTriggered: root.ruleSet = true }
  Connections {
    target: Hyprland
    function onRawEvent(event) { if (event.name === "configreloaded" && !layerRule.running) layerRule.running = true }
  }

  // One per connected screen: what it shows and with which settings (the
  // shared ones with the screen's own laid over, Drift.screenPlan), the image
  // it drifts across, and its windows: a drift, or a still.
  Variants {
    id: scenes
    model: Quickshell.screens

    Scope {
      id: scene
      required property var modelData
      readonly property string name: modelData.name
      readonly property real dpr: modelData.devicePixelRatio > 0 ? modelData.devicePixelRatio : 1
      readonly property int screenW: Math.ceil(modelData.width * dpr)
      readonly property int screenH: Math.ceil(modelData.height * dpr)

      readonly property var plan: Drift.screenPlan(root.config, name, root.screenNames)
      // "drift", "photo", "glow" or "wallpaper" (the usual one, left alone).
      readonly property string show: plan.show
      // The image: one of Omadrift's own by name, or a .dzi anywhere by its path.
      readonly property string source: plan.source !== "" ? root.expandHome(plan.source) : root.share + plan.image + ".dzi"
      // 1 shows the image at full resolution, 0.5 at half, and so on. Never
      // below 1/16: smaller, the star layers stop repeating at one distance. And
      // never finer than the tiles that are here (maxZoom), nor so wide that the
      // image no longer fills this screen (minZoom).
      // Sharing a drifting image with other screens (spansDrift), the zoom is
      // the sharpest screen's and this screen draws the level its share of the
      // wall needs (spanned.level), at its own scale.
      readonly property real zoom: {
        var mine = spannedNow()
        return mine ? mine.lead : Math.min(maxZoom, Math.max(minZoom, motion.zoom > 0 ? Number(motion.zoom) : 0.5))
      }
      // The fastest the view ever moves, in screen pixels per second.
      // 0 holds the view still; depth, if on, keeps moving.
      readonly property real speed: typeof motion.speed === "number" && motion.speed >= 0 ? Math.min(motion.speed, 600) : 2
      // How much to spend drawing it. Every preset redraws in step with the
      // display, on a steady beat:
      //   full       every frame the display shows
      //   balanced   60 a second (every other frame at 120 Hz); the same picture
      //   efficient  as often as the motion needs (Drift.redrawRate): 20 to 60 a
      //              second, so that nothing moves more than a third of a pixel
      //              between redraws
      //   light      as efficient, and one layer, whatever depth is set to: no
      //              star planes to hold in memory, and the least to draw
      // (Drawing at a lower resolution and scaling up was tried and saves
      // nothing: the pass is already about as cheap as the scaling.)
      readonly property string quality: ["full", "balanced", "efficient", "light"].indexOf(motion.quality) >= 0 ? motion.quality : "balanced"
      // How much to exaggerate real perspective: 1 moves every layer as it would
      // for a camera travelling sideways at the pan's speed, 2 twice that; 0 is
      // flat. Unset, it is 1 wherever the layers are there to use. Earlier
      // versions kept pixels here (16 to 64), read as 1.5.
      readonly property real depth: motion.depth === undefined ? 1
        : !(motion.depth > 0) ? 0 : motion.depth > 4 ? 1.5 : Number(motion.depth)
      // Deepens the blacks: 0 leaves the image as it is; 1 squares its brightness curve.
      readonly property real blacks: plan.blacks > 0 ? Math.min(Number(plan.blacks), 2) : 0
      WatchedFile { id: dziFile; path: /\.dzi$/.test(scene.source) ? scene.source : "" }
      readonly property var info: Drift.parseDzi(dziFile.text)
      // A file that wasn't there when the shell started isn't watched, so while
      // there is no image, look again every few seconds: `setup` may be fetching
      // it. The image's other files are read again with it.
      Timer {
        interval: 3000
        repeat: true
        running: root.switchedOn && scene.show !== "wallpaper" && scene.info === null
        onTriggered: { sidecarFile.reread(); depthFile.reread(); packFile.reread(); dziFile.reread() }
      }
      readonly property int level: {
        if (!info) return -1
        var mine = spannedNow()
        return mine ? mine.level : Drift.levelFor(info, zoom)
      }
      readonly property var levelSize: info ? Drift.levelSize(info, level) : null
      readonly property int tileSize: info ? info.tileSize : 512
      // Where the view may go: the rectangle make-tiles found free of the
      // image's empty borders, or the whole image without one.
      WatchedFile { id: sidecarFile; path: /\.dzi$/.test(scene.source) ? scene.source.replace(/\.dzi$/, ".drift.json") : "" }
      readonly property var sidecar: {
        try { return JSON.parse(sidecarFile.text || "{}") || ({}) } catch (e) { return ({}) }
      }
      readonly property var content: sidecar.content || null
      // What the image is and whose it is, as its own metadata says, for the menu.
      readonly property string title: typeof sidecar.title === "string" ? sidecar.title.slice(0, 120) : ""
      readonly property string credit: typeof sidecar.credit === "string" ? sidecar.credit.slice(0, 400) : ""
      readonly property var area: info ? Drift.contentAt(info, level, content) : null
      // A download of the tiles may stop short of the finest level (the standard
      // pack leaves full detail out). <name>.pack.json then says which level is
      // the last one there, and the zoom stops at it.
      WatchedFile { id: packFile; path: /\.dzi$/.test(scene.source) ? scene.source.replace(/\.dzi$/, ".pack.json") : "" }
      readonly property real maxZoom: {
        try {
          var top = JSON.parse(packFile.text || "{}").topLevel
          if (info && top >= 0) return Math.min(1, Math.pow(2, top - Drift.maxLevel(info.width, info.height)))
        } catch (e) {}
        return 1
      }

      // The depth layers from make-layers, described by <name>-depth.json: a
      // base (nebula plus the stars at its distance), up to eight planes of stars
      // with the rate each slides against the nebula, the nebula's relief map and
      // a map of its dust. Used when depth is on and the base matches the plain
      // pyramid.
      readonly property string sourceStem: source.replace(/\.dzi$/, "")
      readonly property string sourceDir: source.replace(/[^/]*$/, "")
      WatchedFile { id: depthFile; path: /\.dzi$/.test(scene.source) ? scene.sourceStem + "-depth.json" : "" }
      readonly property var depthInfo: {
        try {
          var d = JSON.parse(depthFile.text || "null")
          return d && typeof d.base === "string" && Array.isArray(d.planes) ? d : null
        } catch (e) { return null }
      }
      WatchedFile { id: baseDzi; path: scene.depthInfo ? scene.sourceDir + scene.depthInfo.base + ".dzi" : "" }
      readonly property bool layersAvailable: {
        var b = Drift.parseDzi(baseDzi.text)
        return !!(info && b && b.width === info.width && b.height === info.height && b.tileSize === info.tileSize)
      }
      readonly property bool layered: depth > 0 && layersAvailable && quality !== "light"
      readonly property string baseTiles: (layered ? scene.sourceDir + depthInfo.base : sourceStem) + "_files/" + level + "/"
      // Each plane's factor is its real rate times the exaggeration.
      function plane(i) {
        var p = layered && depthInfo.planes[i] ? depthInfo.planes[i] : null
        return p && typeof p.tiles === "string" && isFinite(p.rate)
          ? { tiles: scene.sourceDir + p.tiles + "_files/" + level + "/", rate: Number(p.rate), factor: depth * Number(p.rate),
              index: typeof p.index === "string" ? scene.sourceDir + p.index : "", name: String(p.name), stars: Number(p.stars) || 0 }
          : null
      }
      readonly property var planes: [plane(0), plane(1), plane(2), plane(3), plane(4), plane(5), plane(6), plane(7)]
      readonly property real maxFactor: {
        var top = 0
        for (var p of planes) if (p) top = Math.max(top, Math.abs(p.factor))
        return top
      }
      // The same before the depth setting, for the plan of a span: it settles
      // the level, so it may not depend on it.
      readonly property real topRate: {
        var top = 0, list = depthInfo ? depthInfo.planes : []
        for (var p of list) if (p && isFinite(p.rate)) top = Math.max(top, Math.abs(Number(p.rate)))
        return top
      }
      readonly property real reliefRate: depthInfo && depthInfo.relief && typeof depthInfo.relief.file === "string"
        ? Math.min(0.1, depthInfo.relief.rate > 0 ? Number(depthInfo.relief.rate) : 0.012) : 0
      readonly property var wrap: info && level >= 0 ? Drift.wrapTiles(info, level) : ({ cols: 1, rows: 1 })
      readonly property string reliefSource: layered && depthInfo.relief && typeof depthInfo.relief.file === "string"
        ? scene.sourceDir + depthInfo.relief.file : ""
      // The relief's nearest parts move like stars at this factor.
      readonly property real reliefAmount: reliefSource
        ? depth * Math.min(0.1, depthInfo.relief.rate > 0 ? Number(depthInfo.relief.rate) : 0.012) : 0
      readonly property string dustSource: layered && depthInfo.dust && typeof depthInfo.dust.file === "string"
        ? scene.sourceDir + depthInfo.dust.file : ""
      // The widest view that still fills this screen: zoomed out further, the
      // image would sit in the middle of it with black around.
      readonly property real minZoom: {
        if (!info) return 1 / 16
        if (spanned) return spanned.minZoom
        var c = content && content.width > 0 && content.height > 0 ? content : info
        var fit = Math.min(c.width / Math.max(1, screenW), c.height / Math.max(1, screenH))
        return fit >= 1 ? Math.max(1 / 16, Math.pow(2, -Math.floor(Math.log2(fit)))) : 1
      }

      // A still: a photo, or the glow, a soft, dim wash of this screen's image
      // (its smallest whole tile, blurred). It costs nothing once it is drawn.
      readonly property var photo: show === "photo" && root.photos.length > 0
        ? (root.photoNamed(String(plan.photo)) || root.photos[0]) : null
      // The deepest level of the pyramid that is still a single tile.
      readonly property string glowSource: info
        ? sourceStem + "_files/" + Math.floor(Math.log2(info.tileSize)) + "/0_0." + info.format : ""
      readonly property string stillSource: show === "glow" ? glowSource
        : photo ? root.share + "photos/" + photo.file : ""
      // The part of that tile that is picture, not the mosaic's empty border.
      readonly property rect glowClip: {
        var c = content, i = info
        if (!i || !c || !(c.width > 0 && c.height > 0)) return Qt.rect(0, 0, 0, 0)
        var s = Math.pow(2, Math.floor(Math.log2(i.tileSize)) - Drift.maxLevel(i.width, i.height))
        return Qt.rect(Math.floor(c.x * s), Math.floor(c.y * s), Math.ceil(c.width * s), Math.ceil(c.height * s))
      }

      // One picture across several screens (Drift.wall): whether this screen
      // is one of them, and the box the picture fills (all of them together)
      // as it falls in this screen's window, in logical pixels.
      readonly property bool inSpan: root.wallNow.members.indexOf(name) >= 0
      readonly property bool spansStill: inSpan && show === "photo"
      // A drifting image across them: this screen's part of the plan in use
      // (Drift.spanDrift, root.spanPlan), and the settings that are then the
      // shared ones: zoom, speed, depth and quality. Blacks stay each
      // screen's own. spansDrift says it is to share one; `spanned` follows
      // a moment later where the screens first keep a copy of what they show.
      readonly property bool spansDrift: inSpan && show === "drift"
      // The plan is of one image: as another is chosen, the settings arrive
      // a moment before the plan they come to, and the old plan's level may
      // be one the new image does not have. So the level and the zoom ask
      // spannedNow() and not `spanned`, which is a step behind in that moment.
      function spannedNow() {
        var plan = show === "drift" && root.spanPlan && root.spanPlan.source === source ? root.spanPlan : null
        var mine = plan ? plan.screens[name] : null
        return mine ? Object.assign({ lead: plan.zoom, minZoom: plan.minZoom }, mine) : null
      }
      readonly property var spanned: spannedNow()
      readonly property var motion: spanned ? root.sharedPlan : plan
      // Set by this screen's drift window: it has its desktop in view and
      // something to move, so the spanned screens' clock runs.
      property bool driftWouldMove: false
      function boxIn(wall) {
        var mine = wall.rects[scene.name]
        if (!scene.inSpan || !wall.bounds || !mine) return Qt.rect(0, 0, 0, 0)
        var b = Drift.spanBox(wall.bounds, mine)
        return Qt.rect(b.x, b.y, b.width, b.height)
      }
      readonly property rect spanBox: boxIn(root.wallNow)

      // From a drift to a still or back, the window that is going stays up,
      // picture intact, until the one taking over has shown (the compositor
      // fades that in on top), and goes a moment later. With nothing to take
      // over it hides at once, and the compositor fades it away.
      readonly property bool wantsDrift: show === "drift"
      readonly property bool wantsStill: (show === "photo" || show === "glow") && stillSource !== ""
      property bool driftShown: false
      property bool stillShown: false
      property bool driftStays: false
      property bool stillStays: false
      onWantsDriftChanged: {
        if (wantsDrift) driftStays = false
        else if (driftShown) { driftStays = true; driftLeaves.waits = 0; driftLeaves.restart() }
      }
      onWantsStillChanged: {
        if (wantsStill) stillStays = false
        else if (stillShown) { stillStays = true; stillLeaves.waits = 0; stillLeaves.restart() }
      }
      onStillShownChanged: {
        root.windowChanges++
        if (stillShown && driftStays) { driftLeaves.waits = 9; driftLeaves.restart() }
      }
      onDriftShownChanged: {
        root.windowChanges++
        if (driftShown && stillStays) { stillLeaves.waits = 9; stillLeaves.restart() }
      }
      Timer {
        id: driftLeaves
        property int waits: 0
        interval: 700
        onTriggered: {
          if (scene.wantsStill && !scene.stillShown && ++waits < 5) restart()
          else scene.driftStays = false
        }
      }
      Timer {
        id: stillLeaves
        property int waits: 0
        interval: 700
        onTriggered: {
          if (scene.wantsDrift && !scene.driftShown && scene.info && ++waits < 5) restart()
          else scene.stillStays = false
        }
      }

      // The part of its image a drifting screen is looking at now, as shares of
      // the part the view travels over (which is what the picker's pictures
      // of an image show); null when it isn't drifting.
      function lookingAt() {
        var panel = driftPanels.instances.length > 0 ? driftPanels.instances[0] : null
        if (!panel || !area || !(area.width > 0)) return null
        return { x: (panel.now.view.x - area.x) / area.width, y: (panel.now.view.y - area.y) / area.height,
                 width: panel.viewW / area.width, height: panel.viewH / area.height }
      }

      // What this screen is doing, for `omarchy-shell omadrift status`.
      function report() {
        var panel = driftPanels.instances.length > 0 ? driftPanels.instances[0] : null
        return {
          name: name, size: [modelData.width, modelData.height], pixels: [screenW, screenH],
          at: [modelData.x, modelData.y],
          span: inSpan, wall: root.wallNow.rects[name] || null, physical: root.physicalOf(modelData),
          // Sharing a drifting image: the level it draws and at what scale
          // (screen pixels to one of the level's), and its corner in the box.
          spanned: spanned ? { level: spanned.level, scale: spanned.scale, unit: spanned.unit, offset: [spanned.offX, spanned.offY],
                               draws: [spanned.width, spanned.height], centre: [spanned.centreX, spanned.centreY],
                               zoom: spanned.zoom } : null,
          show: show, image: plan.image, source: source, valid: info !== null,
          title: title, credit: credit, photo: photo ? photo.name : "",
          zoom: zoom, minZoom: minZoom, maxZoom: maxZoom, speed: speed, quality: quality,
          depth: depth, blacks: blacks, layersAvailable: layersAvailable, layered: layered,
          level: level, levelSize: levelSize ? [levelSize.width, levelSize.height] : null, area: area,
          planes: planes.filter(function(p) { return p !== null }).map(function(p) {
            return { name: p.name, stars: p.stars, rate: p.rate, factor: Math.round(p.factor * 1e4) / 1e4 } }),
          relief: reliefAmount, dust: dustSource !== "",
          drifting: panel !== null && panel.shown, still: stillShown,
          drift: panel ? panel.report() : null
        }
      }

      // The drift's window, while this screen drifts and its image is here.
      Variants {
        id: driftPanels
        // (A screen sharing the image with others waits for the plan they share.)
        readonly property bool wanted: (scene.wantsDrift || scene.driftStays) && scene.info && root.clocksLoaded && root.ruleSet && root.present
          && (!scene.spansDrift || scene.spanned !== null || scene.driftShown)
        model: wanted ? [scene.modelData] : []
        onWantedChanged: if (!wanted) root.tidySoon()

        PanelWindow {
          id: panel
          required property var modelData

          screen: modelData
          anchors { top: true; bottom: true; left: true; right: true }
          exclusionMode: ExclusionMode.Ignore
          // Opaque, and says so: the compositor then skips everything underneath
          // (the stock wallpaper's layers) rather than drawing and blending them
          // on every frame. So the window appears only once its first screenful
          // has decoded (the compositor fades it in), and the stock still shows
          // until then.
          color: "black"
          surfaceFormat.opaque: true
          // Leaving for a still, it stays in view until the still has shown.
          visible: shown && root.switchedOn && (scene.wantsDrift || scene.wantsStill)
          onVisibleChanged: scene.driftShown = visible
          WlrLayershell.namespace: "omadrift"
          WlrLayershell.layer: WlrLayer.Background
          WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
          // Clicks go through to the stock background underneath.
          mask: Region {}

          // Sizes come from the screen, not the window, which has none until it
          // shows.
          readonly property real dpr: modelData.devicePixelRatio > 0 ? modelData.devicePixelRatio : 1
          readonly property int screenW: Math.ceil(modelData.width * dpr)
          readonly property int screenH: Math.ceil(modelData.height * dpr)
          // Sharing a drifting image with other screens (Drift.spanDrift): the
          // view, the clock and the centre are then the group's, and the level
          // may be drawn smaller than it is. The screen in the pixels of the
          // level drawn is then larger than its own pixels: everything below
          // that counts in level pixels (the grids, the pass) uses viewW/viewH.
          readonly property var spanned: scene.spanned
          readonly property real viewW: spanned ? spanned.width : screenW
          readonly property real viewH: spanned ? spanned.height : screenH
          readonly property int gridW: Math.ceil(viewW)
          readonly property int gridH: Math.ceil(viewH)
          readonly property real phase: spanned ? root.spanPhase : Drift.phaseFor(modelData.name)
          readonly property var level: scene.levelSize || ({ width: 1, height: 1, cols: 1, rows: 1 })
          readonly property int tile: scene.tileSize
          // For the plane layers, which can't see root.
          readonly property int levelNumber: scene.level
          readonly property var wrap: scene.wrap
          readonly property string format: scene.info ? scene.info.format : "jpg"

          // A window on this screen's workspace hides nearly all of the desktop.
          // Floating windows leave most of it in view, so they don't count.
          readonly property var hyprMonitor: Hyprland.monitorFor(modelData)
          readonly property var workspace: hyprMonitor ? hyprMonitor.activeWorkspace : null
          readonly property bool covered: {
            if (!workspace) return false
            if (workspace.hasFullscreen) return true
            var windows = workspace.toplevels.values
            for (var i = 0; i < windows.length; i++) {
              var ipc = windows[i].lastIpcObject
              if (!ipc || ipc.floating !== true) return true
            }
            return false
          }

          // This screen's drift clock: it runs only while the view moves, in step
          // with the display's frames. A gap longer than a second (a suspend, a
          // stall) counts as one second, so the view never jumps.
          property real driftTime: root.clockFor(modelData.name).t
          property real panDistance: root.clockFor(modelData.name).s
          property real lastTick: Date.now()
          // How far anything gets from the point the dolly and the relief work
          // about: half the screen's diagonal, or for a spanned screen the
          // way to the middle of them all. In the pixels of the level drawn.
          readonly property real reach: spanned ? spanned.reach : Math.sqrt(screenW * screenW + screenH * screenH) / 2
          // A spanned screen's speed is the sharpest screen's: `unit` brings
          // its pixels to this screen's level, `drawn` those to the screen.
          readonly property real unit: spanned ? spanned.unit : 1
          readonly property real drawn: spanned ? spanned.scale : 1
          // The fastest anything moves on this screen, in pixels a second: the
          // pan, or with depth the nearest plane with the loop and dolly. 0 when
          // nothing does, and there is nothing to redraw.
          readonly property real fastest: (scene.layered
            ? Drift.fastest(scene.speed, scene.maxFactor, reach / unit) : scene.speed) * unit * drawn
          // On its own it would be moving now.
          readonly property bool wouldMove: !root.held && shown && (root.behindWindows || !covered) && fastest > 0
          // Spanned, it moves when the group does: while any of them would.
          readonly property bool moving: spanned ? wouldMove && root.spanMoving : wouldMove
          Binding { target: scene; property: "driftWouldMove"; value: panel.spanned !== null && panel.wouldMove }
          // The view eases to a stop and away again (Drift.ease), so frames keep
          // coming for a moment after it is told to stop.
          property real ramp: 0
          readonly property bool animating: !shown ? false
            : spanned ? (root.behindWindows || !covered) && (root.spanMoving || root.spanEasing) : moving || ramp > 0
          onMovingChanged: if (!spanned && moving && ramp === 0) { lastTick = Date.now(); frame = 0 }
          onAnimatingChanged: {
            if (spanned) { if (animating) joinGroup(); return }
            if (animating) return
            ramp = 0
            root.saveClock(modelData.name, driftTime, panDistance)
          }
          // Spanned: this screen's reading of the time (Drift.clockFollow), and
          // where the group's clock puts the view at it.
          property real localMs: 0
          property bool grouped: false
          function joinGroup() {
            var now = Date.now()
            lastTick = now
            frame = 0
            localMs = now
            var at = Drift.clockRead(root.spanAdvance(now), now, root.spanSpeed)
            driftTime = at.t
            panDistance = at.s
            place()
          }
          onSpannedChanged: {
            var now = spanned !== null
            if (now === grouped) { if (now) joinGroup(); return }
            grouped = now
            if (now) { ramp = 0; joinGroup(); return }
            // On its own again: its own clock, from where it left it.
            var own = root.clockFor(modelData.name)
            driftTime = own.t
            panDistance = own.s
            lastTick = Date.now()
            place()
          }
          // Redraw on every frame the display shows, or on every second, third...
          // as the preset and the motion ask (Drift.redrawRate). The skipped
          // frames still call in here, to count: that keeps the redraws on the
          // display's own beat, which a timer would not, and costs one addition.
          readonly property real refresh: {
            var ipc = hyprMonitor ? hyprMonitor.lastIpcObject : null
            return ipc && ipc.refreshRate > 0 ? Number(ipc.refreshRate) : 60
          }
          readonly property int frameSkip: Drift.frameSkip(refresh, Drift.redrawRate(scene.quality, fastest, refresh))
          property int frame: 0
          property var pacing: [0, 0, 0, 0, 0]
          function takePacing() { var p = pacing; pacing = [0, 0, 0, 0, 0]; return p }
          function tick() {
            var now = Date.now()
            var ms = now - lastTick
            pacing[Drift.pacingBin(ms, 1000 * frameSkip / refresh)]++
            var dt = Drift.frameTime(ms, refresh)
            if (spanned) {
              // The group's clock, read at this screen's own even count of frames.
              var clock = root.spanAdvance(now)
              localMs = Drift.clockFollow(localMs, dt * 1000, now)
              var at = Drift.clockRead(clock, localMs, root.spanSpeed)
              driftTime = at.t
              panDistance = at.s
            } else {
              ramp = Drift.rampToward(ramp, moving, dt)
              var gain = Drift.ease(ramp)
              driftTime += dt * gain
              panDistance += scene.speed * dt * gain
            }
            lastTick = now
            place()
          }
          FrameAnimation {
            running: panel.animating
            onTriggered: {
              panel.frame = (panel.frame + 1) % panel.frameSkip
              if (panel.frame === 0) panel.tick()
            }
          }
          Timer {
            interval: 60000
            running: panel.moving && !panel.spanned
            repeat: true
            onTriggered: root.saveClock(panel.modelData.name, panel.driftTime, panel.panDistance)
          }
          // Read the saved clock once; from here on only tick() moves it. A
          // spanned screen takes the group's (its own stays as it was saved).
          Component.onCompleted: {
            driftTime = driftTime; panDistance = panDistance; built = true
            grouped = spanned !== null
            if (grouped) joinGroup()
            else place()
          }
          Component.onDestruction: {
            scene.driftShown = false
            if (shown) root.shownPanels -= 1
            if (grouped) root.saveSpanClock()
            else if (root.clocksLoaded) root.saveClock(modelData.name, driftTime, panDistance)
          }

          readonly property var area: scene.area || ({ x: 0, y: 0, width: 1, height: 1 })
          // Where the view is when every plane sits where it was photographed: the
          // middle of its range. Planes slide from there as the view travels.
          readonly property var travelOrigin: Drift.travelOrigin(area, screenW, screenH)
          // Room around the screen for what the relief and dolly bring into
          // view; more where the point they work about is far off (a span).
          readonly property int margin: !scene.layered ? 0
            : spanned ? Math.max(spanned.margin, Drift.spanMargin(spanned.reach, scene.maxFactor, scene.reliefAmount)) : Drift.MARGIN

          // Everything that moves from one redraw to the next (the view, the
          // camera's small loop and slow dolly, where each layer's texture sits)
          // is worked out in one call, place(), kept in `now`, and handed to the
          // pass in three values. As a chain of bindings, a few per plane, the
          // same sums took a tenth of a processor core at 60 a second. The grids
          // read their first tile from `firstTiles`, which is replaced only when
          // the view crosses into another tile.
          readonly property var frameInputs: ({
            area: area, screenW: viewW, screenH: viewH, phase: phase, tile: tile, margin: margin,
            layered: scene.layered, origin: travelOrigin,
            factors: scene.planes.map(function(p) { return p ? p.factor : null }),
            wrapW: scene.wrap.cols * tile, wrapH: scene.wrap.rows * tile,
            span: spanned ? spanned.span : null
          })
          onFrameInputsChanged: place()
          property var now: Drift.frame(panDistance, driftTime, frameInputs)
          property var firstTiles: now.first
          function columns(a, o) {
            return Qt.matrix4x4(a[o], a[o + 4], a[o + 8], a[o + 12], a[o + 1], a[o + 5], a[o + 9], a[o + 13],
                                a[o + 2], a[o + 6], a[o + 10], a[o + 14], a[o + 3], a[o + 7], a[o + 11], a[o + 15])
          }
          property bool built: false
          function place() {
            if (!built) return
            var s = Drift.frame(panDistance, driftTime, frameInputs)
            now = s
            var f = s.first, old = firstTiles, same = old && old.length === f.length
            for (var i = 0; same && i < f.length; i++) same = old[i] === f[i]
            if (!same) firstTiles = f
            screenPass.perFrame = Qt.matrix4x4(s.base[0], s.camera.x, 0, 0, s.base[1], s.camera.y, 0, 0,
                                               s.view.x, s.dolly, 0, 0, s.view.y, 0, 0, 0)
            screenPass.planesA = columns(s.planes, 0)
            screenPass.planesB = columns(s.planes, 16)
          }

          readonly property alias baseGrid: baseGrid
          readonly property var grids: [baseGrid, layer1.grid, layer2.grid, layer3.grid, layer4.grid,
                                        layer5.grid, layer6.grid, layer7.grid, layer8.grid]
          function slotCount() { var n = 0; for (var g of grids) n += g.slotCount; return n }
          function report() {
            return {
              screen: modelData.name,
              size: [screenW, screenH],
              // The screen in the pixels of the level drawn, and the room kept around it.
              draws: [viewW, viewH], margin: margin,
              view: [Math.round(now.view.x * 1000) / 1000, Math.round(now.view.y * 1000) / 1000],
              camera: [Math.round(now.camera.x * 1000) / 1000, Math.round(now.camera.y * 1000) / 1000],
              dolly: Math.round(now.dolly * 1e6) / 1e6,
              slots: slotCount(),
              tilesReady: readyTiles(),
              shown: shown,
              covered: covered,
              moving: moving,
              // 1 at full speed, 0 at rest, between while it eases.
              pace: Math.round(Drift.ease(spanned && root.spanState.clock ? root.spanState.clock.ramp : ramp) * 1000) / 1000,
              refresh: refresh,
              fps: Math.round(refresh / frameSkip * 10) / 10,
              // The gaps between redraws since the last status, against the gap
              // expected at this rate: well early, early, on the beat, late,
              // well late.
              pacing: takePacing(),
              driftSeconds: Math.round(driftTime),
              panDistance: Math.round(panDistance),
              // One crossing of the image's width at the current speed and zoom.
              // (Spanned: of the box the screens fill, at the sharpest one's level.)
              crossSeconds: Math.round(spanned
                ? (spanned.span.area.width > spanned.span.boxW && scene.speed > 0
                   ? Drift.period(spanned.span.area.width - spanned.span.boxW, scene.speed, 1) / 2 : 0)
                : area.width > screenW && scene.speed > 0 ? Drift.period(area.width - screenW, scene.speed, 1) / 2 : 0),
              // How long the nearest stars take to cross the screen.
              nearestCrossSeconds: Math.round(scene.layered && scene.speed > 0 ? viewW / unit / (scene.speed * (1 + scene.maxFactor)) : 0)
            }
          }

          // Hidden, the stock still showing, until the first screenful has
          // decoded.
          property bool shown: false
          onShownChanged: root.shownPanels += shown ? 1 : -1

          function readyTiles() { var n = 0; for (var g of grids) n += g.readyTiles(); return n }
          // Every layer in use has its list of tiles and has decoded those in view.
          function settled() {
            if (!baseGrid.complete()) return false
            for (var l of [layer1, layer2, layer3, layer4, layer5, layer6, layer7, layer8]) if (!l.ready()) return false
            return true
          }
          function checkShown() {
            if (!shown && screenW > 0) {
              var decoded = true
              for (var g of grids) if (!g.complete()) decoded = false
              // A tile that failed to load counts as done (it stays black and is
              // logged), as long as the image itself is there.
              if (decoded && baseGrid.anyReady()) shown = true
            }
            if (holding && root.pendingConfig === null && !root.planWaits && !holdFade.running && settled()) holdFade.start()
          }

          // The picture as it was just before a change that reloads the tiles,
          // kept on top until the new ones are in, then faded out.
          property bool holding: false
          Connections {
            target: root
            function onHoldRequested() {
              if (!panel.shown) return
              if (panel.holding && !holdFade.running) return   // still showing the picture from before
              holdFade.stop()
              panel.holding = true
              holdover.opacity = 1
              root.awaitingCopies += 1
              holdover.scheduleUpdate()
              holdTimeout.restart()
            }
            function onConfigApplied() { if (panel.holding) Qt.callLater(panel.checkShown) }
          }
          // A tile that never arrives must not leave the old picture up for good.
          Timer { id: holdTimeout; interval: 2500; onTriggered: if (panel.holding && !holdFade.running) holdFade.start() }
          NumberAnimation {
            id: holdFade
            target: holdover
            property: "opacity"
            to: 0
            duration: Style.duration(280)
            easing.type: Easing.OutCubic
            onFinished: { panel.holding = false; holdTimeout.stop() }
          }

          // The tiles each layer has in view, at whole pixels, one texel per
          // screen pixel. Hidden: only their textures are drawn, by the pass below.
          TileGrid {
            id: baseGrid
            tiles: scene.baseTiles
            format: scene.info ? scene.info.format : "jpg"
            level: panel.level; tile: panel.tile; dpr: panel.dpr
            screenW: panel.gridW; screenH: panel.gridH; margin: panel.margin
            firstCol: panel.firstTiles[0]; firstRow: panel.firstTiles[1]
            onTileSettled: if (!panel.shown || panel.holding) Qt.callLater(panel.checkShown)
          }
          PlaneLayer { id: layer1; slot: 1; plane: scene.planes[0]; panel: panel }
          PlaneLayer { id: layer2; slot: 2; plane: scene.planes[1]; panel: panel }
          PlaneLayer { id: layer3; slot: 3; plane: scene.planes[2]; panel: panel }
          PlaneLayer { id: layer4; slot: 4; plane: scene.planes[3]; panel: panel }
          PlaneLayer { id: layer5; slot: 5; plane: scene.planes[4]; panel: panel }
          PlaneLayer { id: layer6; slot: 6; plane: scene.planes[5]; panel: panel }
          PlaneLayer { id: layer7; slot: 7; plane: scene.planes[6]; panel: panel }
          PlaneLayer { id: layer8; slot: 8; plane: scene.planes[7]; panel: panel }
          LayerTexture { id: baseTexture; grid: baseGrid; used: true }
          // The nebula's relief and its dust, small enough to hold whole: 1/16
          // and 1/64 of the image.
          Image {
            id: reliefImage
            visible: false
            source: scene.reliefSource ? Util.fileUrl(scene.reliefSource) : ""
            asynchronous: true
            smooth: true
            mipmap: false
          }
          Image {
            id: dustImage
            visible: false
            source: scene.dustSource ? Util.fileUrl(scene.dustSource) : ""
            asynchronous: true
            smooth: true
            mipmap: false
          }

          // Done ahead, whenever the tiles in view change (every few minutes),
          // so the pass below has almost nothing left to work out per pixel:
          // the base with its blacks deepened and in linear light, as half
          // floats, for the GPU to filter...
          ShaderEffect {
            id: basePrep
            width: baseGrid.width
            height: baseGrid.height
            property var source: baseTexture
            property real gamma: 1 + scene.blacks
            fragmentShader: Qt.resolvedUrl("prep.frag.qsb")
            onLogChanged: if (log) console.warn("omadrift prep shader: " + log)
          }
          ShaderEffectSource {
            id: readyTexture
            sourceItem: basePrep
            hideSource: true
            live: true
            smooth: true
            format: ShaderEffectSource.RGBA16F
            textureSize: Qt.size(baseGrid.texels.x, baseGrid.texels.y)
          }
          // ...and a small map of which 16x16 blocks of each star plane hold
          // any light at all, so only pixels near a star ever read a plane.
          readonly property vector2d planeTexels: layer1.grid.texels
          ShaderEffect {
            id: occupancyPass
            width: panel.planeTexels.x / 16 / panel.dpr
            height: panel.planeTexels.y / 16 / panel.dpr
            visible: scene.layered
            property var plane1: layer1.on ? layer1.texture : baseTexture
            property var plane2: layer2.on ? layer2.texture : baseTexture
            property var plane3: layer3.on ? layer3.texture : baseTexture
            property var plane4: layer4.on ? layer4.texture : baseTexture
            property var plane5: layer5.on ? layer5.texture : baseTexture
            property var plane6: layer6.on ? layer6.texture : baseTexture
            property var plane7: layer7.on ? layer7.texture : baseTexture
            property var plane8: layer8.on ? layer8.texture : baseTexture
            property vector2d planeSize: panel.planeTexels
            property vector4d planesOnA: Qt.vector4d(layer1.on ? 1 : 0, layer2.on ? 1 : 0, layer3.on ? 1 : 0, layer4.on ? 1 : 0)
            property vector4d planesOnB: Qt.vector4d(layer5.on ? 1 : 0, layer6.on ? 1 : 0, layer7.on ? 1 : 0, layer8.on ? 1 : 0)
            fragmentShader: Qt.resolvedUrl("occupancy.frag.qsb")
            onLogChanged: if (log) console.warn("omadrift occupancy shader: " + log)
          }
          ShaderEffectSource {
            id: occupiedTexture
            sourceItem: scene.layered ? occupancyPass : null
            hideSource: true
            live: true
            smooth: false
            textureSize: Qt.size(panel.planeTexels.x / 16, panel.planeTexels.y / 16)
          }

          // The screen as a mesh of 16 px cells: the vertex shader marks, at
          // each corner, which planes have light near it.
          readonly property size meshCells: Qt.size(Math.max(1, Math.ceil(viewW / 16)), Math.max(1, Math.ceil(viewH / 16)))

          // The one pass that reaches the screen, once per redraw. An unused
          // sampler repeats the base; the shader skips it. Nothing else may be
          // redrawn per frame: Qt Quick follows every update of an offscreen
          // texture with a second, identical frame, which doubles the cost.
          ShaderEffect {
            id: screenPass
            anchors.fill: parent
            property var base: baseTexture
            property var ready: readyTexture
            property var occupied: scene.layered ? occupiedTexture : baseTexture
            property var reliefMap: relief
            property vector2d meshCells: Qt.vector2d(panel.meshCells.width, panel.meshCells.height)
            mesh: GridMesh { resolution: scene.layered ? panel.meshCells : Qt.size(1, 1) }
            vertexShader: Qt.resolvedUrl("drift.vert.qsb")
            property var relief: scene.reliefAmount > 0 && reliefImage.status === Image.Ready ? reliefImage : baseTexture
            property var dust: dustImage.status === Image.Ready ? dustImage : baseTexture
            property var plane1: layer1.on ? layer1.texture : baseTexture
            property var plane2: layer2.on ? layer2.texture : baseTexture
            property var plane3: layer3.on ? layer3.texture : baseTexture
            property var plane4: layer4.on ? layer4.texture : baseTexture
            property var plane5: layer5.on ? layer5.texture : baseTexture
            property var plane6: layer6.on ? layer6.texture : baseTexture
            property var plane7: layer7.on ? layer7.texture : baseTexture
            property var plane8: layer8.on ? layer8.texture : baseTexture
            // What place() sets on every redraw. perFrame's columns: where the
            // screen's top-left falls in the base's texture and in the whole
            // image; then the camera's loop and its dolly. planesA and planesB
            // hold a column a plane: where the screen's top-left falls in the
            // plane's texture, and in the plane's whole wrapped image.
            property matrix4x4 perFrame
            property matrix4x4 planesA
            property matrix4x4 planesB
            property vector2d planeSize: panel.planeTexels
            property vector4d factorsA: Qt.vector4d(layer1.factor, layer2.factor, layer3.factor, layer4.factor)
            property vector4d factorsB: Qt.vector4d(layer5.factor, layer6.factor, layer7.factor, layer8.factor)
            property vector4d planesOnA: Qt.vector4d(layer1.on ? 1 : 0, layer2.on ? 1 : 0, layer3.on ? 1 : 0, layer4.on ? 1 : 0)
            property vector4d planesOnB: Qt.vector4d(layer5.on ? 1 : 0, layer6.on ? 1 : 0, layer7.on ? 1 : 0, layer8.on ? 1 : 0)
            // The window in the pixels of the level drawn: drawn smaller, the
            // level's pixels fall between the screen's and the pass's filters
            // blend them. And the point the dolly and relief work about.
            property vector2d screen: Qt.vector2d(panel.viewW, panel.viewH)
            property vector2d centre: panel.spanned ? Qt.vector2d(panel.spanned.centreX, panel.spanned.centreY)
              : Qt.vector2d(panel.screenW / 2, panel.screenH / 2)
            property vector2d baseSize: baseGrid.texels
            property real reliefAmount: scene.reliefAmount > 0 && reliefImage.status === Image.Ready ? scene.reliefAmount : 0
            property real dustOn: scene.dustSource && dustImage.status === Image.Ready ? 1 : 0
            property vector2d levelSize: Qt.vector2d(panel.level.width, panel.level.height)
            property vector2d wrapSize: Qt.vector2d(scene.wrap.cols * panel.tile, scene.wrap.rows * panel.tile)
            fragmentShader: Qt.resolvedUrl("drift.frag.qsb")
            onLogChanged: if (log) console.warn("omadrift shader: " + log)
          }

          // Taken once per change, never per frame (see above).
          ShaderEffectSource {
            id: holdover
            anchors.fill: parent
            visible: panel.holding
            sourceItem: panel.holding ? screenPass : null
            live: false
            hideSource: false
            textureSize: Qt.size(panel.screenW, panel.screenH)
            onScheduledUpdateCompleted: root.copyTaken()
          }

          WallGuide { name: scene.name; dpr: scene.modelData.devicePixelRatio }
        }
      }

      // The still's window.
      Variants {
        id: stillPanels
        readonly property bool wanted: (scene.wantsStill || scene.stillStays) && root.ruleSet && root.present
        model: wanted ? [scene.modelData] : []
        onWantedChanged: if (!wanted) root.tidySoon()

        PanelWindow {
          id: still
          required property var modelData

          screen: modelData
          anchors { top: true; bottom: true; left: true; right: true }
          exclusionMode: ExclusionMode.Ignore
          // As the drift's own window: opaque, in front of the stock wallpaper,
          // shown only once the picture has decoded, and clicks go through.
          color: "black"
          surfaceFormat.opaque: true
          // Latched: the picture loads again once the window shows (its scale
          // is only known then), and hiding for that would never end.
          property bool ready: false
          // Leaving for a drift, it stays in view until the drift has shown.
          visible: ready && root.switchedOn && (scene.wantsStill || scene.wantsDrift)
          WlrLayershell.namespace: "omadrift"
          WlrLayershell.layer: WlrLayer.Background
          WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
          mask: Region {}

          onVisibleChanged: { root.shownStills += visible ? 1 : -1; scene.stillShown = visible }
          Component.onDestruction: { scene.stillShown = false; if (visible) root.shownStills -= 1 }

          // Two pictures. The one in front (`front`) is what the screen shows;
          // another picture loads into the one behind it, out of sight, and
          // fades in over it once decoded, so a change never shows black.
          // What was showing is kept while the screen moves on to a drift.
          property int front: 0
          readonly property var pictures: [pictureA, pictureB]
          // The spanned picture's box and the size to decode it for; kept
          // when this screen leaves the span, for the picture on its way out.
          property rect box
          property size decode
          Connections {
            target: scene
            function onSpanBoxChanged() { if (scene.spanBox.width > 0) still.box = scene.spanBox }
            function onSpansStillChanged() { still.follow() }
          }
          Connections {
            target: root
            function onSpanDecodeChanged() { if (root.spanDecode.width > 0) still.decode = root.spanDecode }
          }
          function follow() {
            if (scene.stillSource === "") return
            var glow = scene.show === "glow", showing = pictures[front]
            if (showing.path === scene.stillSource && showing.glow === glow && !fade.running) {
              // The same picture, joining or leaving the span: it moves, nothing loads.
              showing.spanned = scene.spansStill
              pictures[1 - front].path = ""
              return
            }
            if (fade.running) fade.complete()
            var next = pictures[1 - front]
            next.opacity = 0
            next.glow = glow
            next.cutout = scene.glowClip
            next.whole = !glow && !!scene.photo && scene.photo.fit === "whole"
            next.spanned = scene.spansStill
            next.path = scene.stillSource
          }
          function landed(index, ok) {
            if (index === front || pictures[index].path === "") return   // the one in view, loading again
            if (!ok) { console.warn("omadrift: can't show " + pictures[index].path); pictures[index].path = ""; return }
            if (!ready) { pictures[index].opacity = 1; front = index; ready = true; return }
            fade.target = pictures[index]
            fade.start()
          }
          Component.onCompleted: { box = scene.spanBox; decode = root.spanDecode; follow() }
          Connections {
            target: scene
            function onStillSourceChanged() { still.follow() }
            function onShowChanged() { still.follow() }
          }
          NumberAnimation {
            id: fade
            property: "opacity"
            to: 1
            duration: Style.duration(450)
            easing.type: Easing.OutCubic
            onFinished: {
              var old = still.pictures[still.front]
              still.front = 1 - still.front
              old.opacity = 0
              old.path = ""
            }
          }

          StillPicture {
            id: pictureA
            z: still.front === 0 ? 0 : 1
            box: still.box
            decode: still.decode
            onSettled: function(ok) { still.landed(0, ok) }
          }
          StillPicture {
            id: pictureB
            z: still.front === 1 ? 0 : 1
            box: still.box
            decode: still.decode
            onSettled: function(ok) { still.landed(1, ok) }
          }

          WallGuide { name: scene.name; dpr: scene.modelData.devicePixelRatio }
        }
      }
    }
  }

  // The alignment guide (guide.frag) over a screen's picture while the picker
  // asks for it: one pattern of squares, slanted lines and circles laid out
  // on the wall, of which each spanned screen draws the part under it. It
  // follows an arrangement being tried as the picture does.
  component WallGuide: ShaderEffect {
    property string name: ""
    property real dpr: 1
    readonly property var place: root.wallNow.rects[name] || null
    readonly property var around: root.wallNow.bounds
    anchors.fill: parent
    z: 100
    visible: root.guide && place !== null && place.member === true && !!around
    property vector4d rect: place ? Qt.vector4d(place.x, place.y, place.width, place.height) : Qt.vector4d(0, 0, 1, 1)
    property vector4d box: around ? Qt.vector4d(around.x, around.y, around.width, around.height) : Qt.vector4d(0, 0, 1, 1)
    // This screen's device pixels to a wall unit.
    property real px: (dpr > 0 ? dpr : 1) / (place && place.scale > 0 ? place.scale : 1)
    // The squares' side, in wall units.
    property real cell: 80
    fragmentShader: Qt.resolvedUrl("guide.frag.qsb")
    onLogChanged: if (log) console.warn("omadrift guide shader: " + log)
  }

  // A still picture filling its window: a photo cropped to fit, decoded at the
  // screen's size, or the glow, a picture decoded small, blurred and dimmed
  // once, and stretched over the screen.
  component StillPicture: Item {
    id: pic
    property string path: ""
    property bool glow: false
    // The part of the picture's file to show, for the glow; none for all of it.
    property rect cutout
    // All of the picture on black, rather than filling the screen and losing its edges.
    property bool whole: false
    // One picture across several screens: this window shows its share. `box`
    // is the box the picture fills (every spanned screen together) as it
    // falls in this window, and `decode` the size to decode the picture for,
    // in screen pixels.
    property bool spanned: false
    property rect box
    property size decode
    readonly property bool boxed: spanned && !glow && box.width > 0 && box.height > 0
    signal settled(bool ok)
    anchors.fill: parent
    opacity: 0
    readonly property int glowW: 192
    readonly property int glowH: Math.max(1, Math.round(glowW * height / Math.max(1, width)))

    Image {
      // In the middle of the window; spanning, over the box, where filling it
      // (or fitting inside it) is the same picture on every screen.
      x: pic.boxed ? pic.box.x : Math.round((pic.width - width) / 2)
      y: pic.boxed ? pic.box.y : Math.round((pic.height - height) / 2)
      width: pic.boxed ? pic.box.width : pic.glow ? pic.glowW : pic.width
      height: pic.boxed ? pic.box.height : pic.glow ? pic.glowH : pic.height
      // Stretched a little past the screen: a blur fades out at its edges.
      scale: pic.glow && pic.width > 0 ? 1.3 * pic.width / pic.glowW : 1
      sourceClipRect: pic.glow && pic.cutout.width > 0 ? pic.cutout : undefined
      source: pic.path !== "" ? Util.fileUrl(pic.path) : ""
      sourceSize: pic.glow || !(pic.width > 0) ? undefined
        : pic.boxed && pic.decode.width > 0 ? pic.decode
        : Qt.size(Math.ceil(pic.width * Screen.devicePixelRatio), Math.ceil(pic.height * Screen.devicePixelRatio))
      fillMode: pic.whole ? Image.PreserveAspectFit : Image.PreserveAspectCrop
      asynchronous: true
      cache: false
      smooth: true
      retainWhileLoading: true
      onStatusChanged: {
        if (status === Image.Ready) pic.settled(true)
        else if (status === Image.Error) pic.settled(false)
      }
      layer.enabled: pic.glow
      layer.smooth: true
      layer.effect: MultiEffect {
        blurEnabled: true
        blur: 1
        blurMax: 32
        brightness: -0.1
        saturation: 0.1
      }
    }
  }

  // A layer's tiles as one texture, read texel by texel by the shader, which
  // filters by hand at texel centres. A star plane's is also read filtered
  // once at the corner four texels share, to skip black ones cheaply.
  component LayerTexture: ShaderEffectSource {
    property Item grid: null
    property bool used: false
    property bool filtered: false
    sourceItem: used ? grid : null
    live: used
    hideSource: true
    smooth: filtered
    textureSize: grid ? Qt.size(grid.texels.x, grid.texels.y) : Qt.size(1, 1)
  }

  // One plane of stars: its tiles, wrapping around the image, as one texture,
  // and where it is seen from. Only tiles with stars exist (make-layers lists
  // them in the plane's index); the grid waits for the list before asking.
  component PlaneLayer: Item {
    id: layer
    property var plane: null
    property var panel: null
    // Which entry of the panel's first tiles (firstTiles) is this plane's: 1 to 8.
    property int slot: 0
    readonly property bool on: plane !== null && panel !== null
    readonly property alias grid: planeGrid
    readonly property alias texture: planeTexture

    readonly property real factor: on ? plane.factor : 0

    // Given another file to read (another image's plane), the text is the
    // old file's for a moment: `indexRead` says which file it is of, so that
    // one image's tiles are never asked for by another's list.
    WatchedFile {
      id: indexFile
      path: layer.on && layer.plane.index ? layer.plane.index : ""
      onPathChanged: {
        layer.indexRead = ""
        // After the file's own reading, which is also put off until later.
        // (By then the plane may be gone with its screen.)
        Qt.callLater(function() { Qt.callLater(function() { if (indexFile && layer) layer.indexRead = indexFile.path }) })
      }
      Component.onCompleted: layer.indexRead = path
    }
    property string indexRead: ""
    // "" when the plane has every tile (no index); null until the index is read.
    function listNow() {
      if (!on) return null
      if (!plane.index) return ""
      if (indexRead !== plane.index) return null
      try {
        var j = JSON.parse(indexFile.text || "null")
        var s = j && j.levels ? j.levels[String(panel.levelNumber)] : null
        return typeof s === "string" ? s : null
      } catch (e) { return null }
    }
    readonly property var present: listNow()
    // The list with the folder it is of, as one value: the image, the level
    // and the list change one after the other, and tiles asked for in
    // between (one's folder by another's list) would not be there.
    readonly property var sheet: {
      var list = listNow()
      var folder = on && plane.tiles ? String(plane.tiles) : ""
      var fits = list !== null && folder.endsWith("/" + panel.levelNumber + "/")
      return { folder: fits ? folder : "", list: fits ? list : "" }
    }

    TileGrid {
      id: planeGrid
      tiles: layer.sheet.folder
      sheet: layer.sheet
      wrapCols: layer.panel ? layer.panel.wrap.cols : 0
      wrapRows: layer.panel ? layer.panel.wrap.rows : 0
      format: layer.panel ? layer.panel.format : "jpg"
      level: layer.panel ? layer.panel.level : ({ width: 1, height: 1, cols: 1, rows: 1 })
      tile: layer.panel ? layer.panel.tile : 512
      dpr: layer.panel ? layer.panel.dpr : 1
      screenW: layer.panel ? layer.panel.gridW : 0
      screenH: layer.panel ? layer.panel.gridH : 0
      margin: layer.panel ? layer.panel.margin : 0
      firstCol: layer.panel ? layer.panel.firstTiles[2 * layer.slot] : 0
      firstRow: layer.panel ? layer.panel.firstTiles[2 * layer.slot + 1] : 0
      onTileSettled: layer.recheck()
    }
    // In use, it is ready once its list of tiles is read and those in view decoded.
    function ready() { return !on || (present !== null && planeGrid.complete()) }
    function recheck() { if (panel && (!panel.shown || panel.holding)) Qt.callLater(panel.checkShown) }
    onPresentChanged: recheck()
    LayerTexture { id: planeTexture; grid: planeGrid; used: layer.on; filtered: true }
  }

  // One layer's tiles in view. Slots wrap around: slot i always holds the tile
  // congruent to i among those starting at the first in view, so moving one
  // tile on reloads just the row or column that left the screen.
  component TileGrid: Item {
    id: grid
    property string tiles: ""        // the level's folder, ending in "/"; empty for none
    property string format: "jpg"
    property var level: ({ width: 1, height: 1, cols: 1, rows: 1 })
    property int tile: 512
    property real dpr: 1
    property int screenW: 0
    property int screenH: 0
    property int margin: 0           // extra pixels kept around the screen on every side
    // The first tile in view, from the panel's frame (Drift.frame).
    property int firstCol: 0
    property int firstRow: 0
    // Wrapping: after this many tiles the image starts again (0: no wrap),
    // so the view may be anywhere, even off the image's left or top.
    property int wrapCols: 0
    property int wrapRows: 0
    // Which tiles exist: { folder, list }, the list '1' or '0' row by row
    // across the level ("" for all) and the folder it is of. null where
    // every tile exists (the image itself). Used only while it is this
    // folder's and this level's: while an image or a zoom is being changed
    // the folder, the level and the list arrive one after the other.
    property var sheet: null
    readonly property string present: sheet ? sheet.list : ""
    readonly property bool listed: sheet === null
      || (sheet.folder === tiles && (present === "" || present.length === level.cols * level.rows))
    // What says which files the tiles are (the folder, the level, the list)
    // comes from several places that follow a change one after the other, so
    // for a moment the folder may be the new image's and the level the old
    // one's. No tile is asked for until they have all arrived: `steady` goes
    // false at the first of them and true again once the change has run its
    // course. (Such a change reloads the tiles in any case, and the panel
    // keeps its picture from before meanwhile.)
    property bool steady: true
    function unsettle() { steady = false; Qt.callLater(grid.settle) }
    function settle() { steady = true; tileSettled() }
    // The level and the list are made anew whenever something they are
    // worked out from changes (the depth setting, say), mostly the same as
    // before: only a real change counts.
    property string levelWas: ""
    property string sheetWas: ""
    onTilesChanged: unsettle()
    onLevelChanged: {
      var now = [level.width, level.height, level.cols, level.rows].join("x")
      if (now !== levelWas) { levelWas = now; unsettle() }
    }
    onFormatChanged: unsettle()
    onSheetChanged: {
      var now = sheet ? sheet.folder + "|" + sheet.list : ""
      if (now !== sheetWas) { sheetWas = now; unsettle() }
    }
    onWrapColsChanged: unsettle()
    onWrapRowsChanged: unsettle()
    signal tileSettled()

    readonly property int cols: Drift.slotCount(screenW + 2 * margin, tile, wrapCols > 0 ? wrapCols : level.cols)
    readonly property int rows: Drift.slotCount(screenH + 2 * margin, tile, wrapRows > 0 ? wrapRows : level.rows)
    readonly property vector2d texels: Qt.vector2d(cols * tile, rows * tile)
    readonly property int slotCount: slots.count

    width: cols * tile / dpr
    height: rows * tile / dpr

    function readyTiles() {
      var ready = 0
      for (var i = 0; i < slots.count; i++) {
        var t = slots.itemAt(i)
        if (t && (!t.inside || t.status === Image.Ready)) ready++
      }
      return ready
    }
    // Nothing in view is still loading. A tile that failed counts: waiting
    // for it would wait for ever.
    function complete() {
      if (!steady) return false
      for (var i = 0; i < slots.count; i++) {
        var t = slots.itemAt(i)
        if (!t || (t.inside && t.status !== Image.Ready && t.status !== Image.Error)) return false
      }
      return true
    }
    function anyReady() {
      for (var i = 0; i < slots.count; i++) {
        var t = slots.itemAt(i)
        if (t && t.inside && t.status === Image.Ready) return true
      }
      return false
    }

    Repeater {
      id: slots
      model: grid.tiles !== "" && grid.screenW > 0 ? grid.cols * grid.rows : 0

      Image {
        required property int index
        // Where the slot sits (col, row), and the image tile it shows there.
        readonly property int col: Drift.slotTile(index % grid.cols, grid.firstCol, grid.cols)
        readonly property int row: Drift.slotTile(Math.floor(index / grid.cols), grid.firstRow, grid.rows)
        readonly property int tileCol: grid.wrapCols > 0 ? Drift.wrapIndex(col, grid.wrapCols) : col
        readonly property int tileRow: grid.wrapRows > 0 ? Drift.wrapIndex(row, grid.wrapRows) : row
        readonly property bool inside: grid.steady && grid.listed && tileCol < grid.level.cols && tileRow < grid.level.rows
          && (grid.present === "" || grid.present.charAt(tileRow * grid.level.cols + tileCol) === "1")

        x: (col - grid.firstCol) * grid.tile / grid.dpr
        y: (row - grid.firstRow) * grid.tile / grid.dpr
        width: Math.max(0, Math.min(grid.tile, grid.level.width - tileCol * grid.tile)) / grid.dpr
        height: Math.max(0, Math.min(grid.tile, grid.level.height - tileRow * grid.tile)) / grid.dpr
        source: inside ? Util.fileUrl(grid.tiles + tileCol + "_" + tileRow + "." + grid.format) : ""
        // Qt loads every picture again when its window first shows on a
        // scaled display (only then is the scale known). A tile loading the
        // file it already shows stays in view meanwhile, or the whole
        // desktop would go black and fill in again; one given a different
        // tile is hidden until that one is in.
        retainWhileLoading: true
        property string loaded: ""
        visible: inside && (status === Image.Ready || (status === Image.Loading && loaded !== "" && loaded === String(source)))
        asynchronous: true
        cache: false
        smooth: false
        mipmap: false
        onStatusChanged: {
          if (status === Image.Ready) loaded = String(source)
          else if (status === Image.Error) console.warn("omadrift: missing tile " + source)
          grid.tileSettled()
        }
      }
    }
  }
}
