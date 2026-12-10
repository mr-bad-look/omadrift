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
  readonly property string source: expandHome(typeof config.source === "string" && config.source
    ? config.source : "~/.local/share/omadrift/gum31.dzi")
  // 1 shows the image at full resolution, 0.5 at half, and so on. Never
  // below 1/16: smaller, the star layers stop repeating at one distance. And
  // never finer than the tiles that are here (maxZoom).
  readonly property real zoom: Math.min(maxZoom, config.zoom > 0 ? Math.max(1 / 16, Number(config.zoom)) : 0.5)
  // The fastest the view ever moves, in screen pixels per second.
  // 0 holds the view still; depth, if on, keeps moving.
  readonly property real speed: typeof config.speed === "number" && config.speed >= 0 ? Math.min(config.speed, 600) : 2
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
  readonly property string quality: ["full", "balanced", "efficient", "light"].indexOf(config.quality) >= 0 ? config.quality : "balanced"
  // A video wallpaper playing underneath can't be seen, so it is paused
  // (owe pause) while the drift shows, and set going again after.
  readonly property bool pauseVideo: config.pauseVideoWallpaper !== false
  // Keep moving behind windows too, where it is mostly hidden but still costs
  // a full redraw every frame.
  readonly property bool behindWindows: config.behindWindows === true
  // How much to exaggerate real perspective: 1 moves every layer as it would
  // for a camera travelling sideways at the pan's speed, 2 twice that; 0 is
  // flat. Unset, it is 1 wherever the layers are there to use. Earlier
  // versions kept pixels here (16 to 64), read as 1.5.
  readonly property real depth: config.depth === undefined ? 1
    : !(config.depth > 0) ? 0 : config.depth > 4 ? 1.5 : Number(config.depth)
  // Deepens the blacks: 0 leaves the image as it is; 1 squares its brightness curve.
  readonly property real blacks: config.blacks > 0 ? Math.min(Number(config.blacks), 2) : 0

  WatchedFile { id: dziFile; path: /\.dzi$/.test(root.source) ? root.source : "" }
  readonly property var info: Drift.parseDzi(dziFile.text)
  // A file that wasn't there when the shell started isn't watched, so while
  // there is no image, look again every few seconds: `setup` may be fetching
  // it. The image's other files are read again with it.
  Timer {
    interval: 3000
    repeat: true
    running: root.switchedOn && root.info === null
    onTriggered: { sidecarFile.reread(); depthFile.reread(); packFile.reread(); dziFile.reread() }
  }
  readonly property int level: info ? Drift.levelFor(info, zoom) : -1
  readonly property var levelSize: info ? Drift.levelSize(info, level) : null
  readonly property int tileSize: info ? info.tileSize : 512
  // Where the view may go: the rectangle make-tiles found free of the
  // image's empty borders, or the whole image without one.
  WatchedFile { id: sidecarFile; path: /\.dzi$/.test(root.source) ? root.source.replace(/\.dzi$/, ".drift.json") : "" }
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
  WatchedFile { id: packFile; path: /\.dzi$/.test(root.source) ? root.source.replace(/\.dzi$/, ".pack.json") : "" }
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
  WatchedFile { id: depthFile; path: /\.dzi$/.test(root.source) ? root.sourceStem + "-depth.json" : "" }
  readonly property var depthInfo: {
    try {
      var d = JSON.parse(depthFile.text || "null")
      return d && typeof d.base === "string" && Array.isArray(d.planes) ? d : null
    } catch (e) { return null }
  }
  WatchedFile { id: baseDzi; path: root.depthInfo ? root.sourceDir + root.depthInfo.base + ".dzi" : "" }
  readonly property bool layersAvailable: {
    var b = Drift.parseDzi(baseDzi.text)
    return !!(info && b && b.width === info.width && b.height === info.height && b.tileSize === info.tileSize)
  }
  readonly property bool layered: depth > 0 && layersAvailable && quality !== "light"
  readonly property string baseTiles: (layered ? root.sourceDir + depthInfo.base : sourceStem) + "_files/" + level + "/"
  // Each plane's factor is its real rate times the exaggeration.
  function plane(i) {
    var p = layered && depthInfo.planes[i] ? depthInfo.planes[i] : null
    return p && typeof p.tiles === "string" && isFinite(p.rate)
      ? { tiles: root.sourceDir + p.tiles + "_files/" + level + "/", rate: Number(p.rate), factor: depth * Number(p.rate),
          index: typeof p.index === "string" ? root.sourceDir + p.index : "", name: String(p.name), stars: Number(p.stars) || 0 }
      : null
  }
  readonly property var planes: [plane(0), plane(1), plane(2), plane(3), plane(4), plane(5), plane(6), plane(7)]
  readonly property real maxFactor: {
    var top = 0
    for (var p of planes) if (p) top = Math.max(top, Math.abs(p.factor))
    return top
  }
  readonly property var wrap: info && level >= 0 ? Drift.wrapTiles(info, level) : ({ cols: 1, rows: 1 })
  readonly property string reliefSource: layered && depthInfo.relief && typeof depthInfo.relief.file === "string"
    ? root.sourceDir + depthInfo.relief.file : ""
  // The relief's nearest parts move like stars at this factor.
  readonly property real reliefAmount: reliefSource
    ? depth * Math.min(0.1, depthInfo.relief.rate > 0 ? Number(depthInfo.relief.rate) : 0.012) : 0
  readonly property string dustSource: layered && depthInfo.dust && typeof depthInfo.dust.file === "string"
    ? root.sourceDir + depthInfo.dust.file : ""

  // Several monitors. "screens" names the ones that drift; unset, or with
  // none of them connected, they all do. The others show what "elsewhere"
  // says: "wallpaper" leaves the usual wallpaper alone, "glow" is a soft, dim
  // wash of the image's own colours (its smallest whole tile, blurred),
  // "photo" a still picture from the photos folder beside the tiles ("photo"
  // names it; `setup` fetches them). A still costs nothing once it is drawn.
  readonly property var screenNames: Quickshell.screens.map(function(s) { return s.name })
  readonly property var driftNames: Drift.driftScreens(config.screens, screenNames)
  readonly property string elsewhere: ["glow", "photo"].indexOf(config.elsewhere) >= 0 ? config.elsewhere : "wallpaper"
  WatchedFile { id: photosFile; path: root.info ? root.sourceDir + "photos/index.json" : "" }
  readonly property var photos: {
    try { return Drift.photoList(JSON.parse(photosFile.text || "null")) } catch (e) { return [] }
  }
  function photoNamed(name) {
    for (var p of photos) if (p.name === name) return p
    return null
  }
  // The photo shown: the one named, else the first (the drift's own image).
  readonly property var photo: elsewhere === "photo" && photos.length > 0
    ? (photoNamed(String(config.photo)) || photos[0]) : null
  // The deepest level of the pyramid that is still a single tile.
  readonly property string glowSource: info
    ? sourceStem + "_files/" + Math.floor(Math.log2(info.tileSize)) + "/0_0." + info.format : ""
  readonly property string stillSource: elsewhere === "glow" ? glowSource
    : photo ? sourceDir + "photos/" + photo.file : ""

  // Held still: for now (drift pause, until the shell restarts) or for good
  // ("paused": true in the settings).
  property bool paused: false
  readonly property bool held: paused || config.paused === true

  // The stock video wallpaper (OWE), if there is one, keeps decoding under
  // the drift where nobody can see it. Pause it while a drift panel shows,
  // unless it was paused by hand already; a marker file remembers that the
  // pause is ours, so only that one is ever undone, also after a restart.
  // Only once every screen is covered, by a drift or a still: on a screen
  // left to the usual wallpaper, a video one should keep playing.
  property int shownPanels: 0
  property int shownStills: 0
  readonly property bool hidingStock: switchedOn && shownPanels > 0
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
  // then went s = t * speed.
  function clockFor(name) {
    var c = root.clocks[name]
    var ok = function(v) { return Number(v) >= 0 && isFinite(v) ? Number(v) : 0 }
    if (c && typeof c === "object") return { t: ok(c.t), s: ok(c.s) }
    return { t: ok(c), s: ok(c) * root.speed }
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
      && Drift.reloadKey(parsed) !== Drift.reloadKey(root.config)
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
    if (root.pendingConfig === null) return
    root.config = root.pendingConfig
    root.pendingConfig = null
    root.configApplied()
  }
  // A panel that isn't being drawn (hidden behind a fullscreen window, say)
  // never reports its copy; don't wait for it.
  Timer { id: applyTimer; interval: 200; onTriggered: root.applyPending() }

  function expandHome(path) {
    return String(path).replace(/^~(?=\/)/, root.home)
  }


  ShellIpc {
    target: "omadrift"

    function pause(): void { root.paused = true }
    function resume(): void { root.paused = false }
    function toggle(): void { root.paused = !root.paused }

    function status(): string {
      // Photos fetched after the drift started (setup) are found here.
      if (root.info && root.photos.length === 0) photosFile.reread()
      var screens = []
      for (var panel of panels.instances) {
        screens.push({
          screen: panel.modelData.name,
          size: [panel.screenW, panel.screenH],
          view: [Math.round(panel.now.view.x * 1000) / 1000, Math.round(panel.now.view.y * 1000) / 1000],
          camera: [Math.round(panel.now.camera.x * 1000) / 1000, Math.round(panel.now.camera.y * 1000) / 1000],
          dolly: Math.round(panel.now.dolly * 1e6) / 1e6,
          slots: panel.slotCount(),
          tilesReady: panel.readyTiles(),
          shown: panel.shown,
          covered: panel.covered,
          moving: panel.moving,
          // 1 at full speed, 0 at rest, between while it eases.
          pace: Math.round(Drift.ease(panel.ramp) * 1000) / 1000,
          refresh: panel.refresh,
          fps: Math.round(panel.refresh / panel.frameSkip * 10) / 10,
          // The gaps between redraws since the last status, against the gap
          // expected at this rate: well early, early, on the beat, late,
          // well late.
          pacing: panel.takePacing(),
          driftSeconds: Math.round(panel.driftTime),
          panDistance: Math.round(panel.panDistance),
          // One crossing of the image's width at the current speed and zoom.
          crossSeconds: Math.round(panel.area.width > panel.screenW && root.speed > 0
            ? Drift.period(panel.area.width - panel.screenW, root.speed, 1) / 2 : 0),
          // How long the nearest stars take to cross the screen.
          nearestCrossSeconds: Math.round(root.layered && root.speed > 0 ? panel.screenW / (root.speed * (1 + root.maxFactor)) : 0)
        })
      }
      return JSON.stringify({
        source: root.source,
        title: root.title,
        credit: root.credit,
        on: root.switchedOn,
        valid: root.info !== null,
        level: root.level,
        levelSize: root.levelSize ? [root.levelSize.width, root.levelSize.height] : null,
        area: root.area,
        zoom: root.zoom,
        maxZoom: root.maxZoom,
        monitors: Quickshell.screens.map(function(s) {
          return { name: s.name, size: [s.width, s.height], drifting: root.driftNames.indexOf(s.name) >= 0 } }),
        elsewhere: root.elsewhere,
        photo: root.photo ? root.photo.name : "",
        photos: root.photos.map(function(p) { return { name: p.name, title: p.title, credit: p.credit } }),
        speed: root.speed,
        quality: root.quality,
        videoPaused: root.hidingStock && root.pauseVideo,
        behindWindows: root.behindWindows,
        depth: root.depth,
        layersAvailable: root.layersAvailable,
        planes: root.planes.filter(function(p) { return p !== null }).map(function(p) {
          return { name: p.name, stars: p.stars, rate: p.rate, factor: Math.round(p.factor * 1e4) / 1e4 } }),
        relief: root.reliefAmount,
        dust: root.dustSource !== "",
        layered: root.layered,
        blacks: root.blacks,
        paused: root.held,
        screens: screens
      })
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

  Variants {
    id: panels
    model: root.info && root.clocksLoaded && root.ruleSet && root.present
      ? Quickshell.screens.filter(function(s) { return root.driftNames.indexOf(s.name) >= 0 }) : []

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
      visible: shown && root.switchedOn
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
      readonly property real phase: Drift.phaseFor(modelData.name)
      readonly property var level: root.levelSize || ({ width: 1, height: 1, cols: 1, rows: 1 })
      readonly property int tile: root.tileSize
      // For the plane layers, which can't see root.
      readonly property int levelNumber: root.level
      readonly property var wrap: root.wrap
      readonly property string format: root.info ? root.info.format : "jpg"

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
      // The fastest anything moves on this screen, in pixels a second: the
      // pan, or with depth the nearest plane with the loop and dolly. 0 when
      // nothing does, and there is nothing to redraw.
      readonly property real fastest: root.layered
        ? Drift.fastest(root.speed, root.maxFactor, Math.sqrt(screenW * screenW + screenH * screenH) / 2) : root.speed
      readonly property bool moving: !root.held && shown && (root.behindWindows || !covered) && fastest > 0
      // The view eases to a stop and away again (Drift.ease), so frames keep
      // coming for a moment after it is told to stop.
      property real ramp: 0
      readonly property bool animating: shown && (moving || ramp > 0)
      onMovingChanged: if (moving && ramp === 0) { lastTick = Date.now(); frame = 0 }
      onAnimatingChanged: {
        if (animating) return
        ramp = 0
        root.saveClock(modelData.name, driftTime, panDistance)
      }
      // Redraw on every frame the display shows, or on every second, third...
      // as the preset and the motion ask (Drift.redrawRate). The skipped
      // frames still call in here, to count: that keeps the redraws on the
      // display's own beat, which a timer would not, and costs one addition.
      readonly property real refresh: {
        var ipc = hyprMonitor ? hyprMonitor.lastIpcObject : null
        return ipc && ipc.refreshRate > 0 ? Number(ipc.refreshRate) : 60
      }
      readonly property int frameSkip: Drift.frameSkip(refresh, Drift.redrawRate(root.quality, fastest, refresh))
      property int frame: 0
      property var pacing: [0, 0, 0, 0, 0]
      function takePacing() { var p = pacing; pacing = [0, 0, 0, 0, 0]; return p }
      function tick() {
        var now = Date.now()
        var ms = now - lastTick
        pacing[Drift.pacingBin(ms, 1000 * frameSkip / refresh)]++
        var dt = Drift.frameTime(ms, refresh)
        ramp = Drift.rampToward(ramp, moving, dt)
        var gain = Drift.ease(ramp)
        driftTime += dt * gain
        panDistance += root.speed * dt * gain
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
        running: panel.moving
        repeat: true
        onTriggered: root.saveClock(panel.modelData.name, panel.driftTime, panel.panDistance)
      }
      // Read the saved clock once; from here on only tick() moves it.
      Component.onCompleted: { driftTime = driftTime; panDistance = panDistance; built = true; place() }
      Component.onDestruction: {
        if (shown) root.shownPanels -= 1
        if (root.clocksLoaded) root.saveClock(modelData.name, driftTime, panDistance)
      }

      readonly property var area: root.area || ({ x: 0, y: 0, width: 1, height: 1 })
      // Where the view is when every plane sits where it was photographed: the
      // middle of its range. Planes slide from there as the view travels.
      readonly property var travelOrigin: Drift.travelOrigin(area, screenW, screenH)
      // Room around the screen for what the relief and dolly bring into view.
      readonly property int margin: root.layered ? 64 : 0

      // Everything that moves from one redraw to the next (the view, the
      // camera's small loop and slow dolly, where each layer's texture sits)
      // is worked out in one call, place(), kept in `now`, and handed to the
      // pass in three values. As a chain of bindings, a few per plane, the
      // same sums took a tenth of a processor core at 60 a second. The grids
      // read their first tile from `firstTiles`, which is replaced only when
      // the view crosses into another tile.
      readonly property var frameInputs: ({
        area: area, screenW: screenW, screenH: screenH, phase: phase, tile: tile, margin: margin,
        layered: root.layered, origin: travelOrigin,
        factors: root.planes.map(function(p) { return p ? p.factor : null }),
        wrapW: root.wrap.cols * tile, wrapH: root.wrap.rows * tile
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
        if (holding && root.pendingConfig === null && !holdFade.running && settled()) holdFade.start()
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
        tiles: root.baseTiles
        format: root.info ? root.info.format : "jpg"
        level: panel.level; tile: panel.tile; dpr: panel.dpr
        screenW: panel.screenW; screenH: panel.screenH; margin: panel.margin
        firstCol: panel.firstTiles[0]; firstRow: panel.firstTiles[1]
        onTileSettled: if (!panel.shown || panel.holding) Qt.callLater(panel.checkShown)
      }
      PlaneLayer { id: layer1; slot: 1; plane: root.planes[0]; panel: panel }
      PlaneLayer { id: layer2; slot: 2; plane: root.planes[1]; panel: panel }
      PlaneLayer { id: layer3; slot: 3; plane: root.planes[2]; panel: panel }
      PlaneLayer { id: layer4; slot: 4; plane: root.planes[3]; panel: panel }
      PlaneLayer { id: layer5; slot: 5; plane: root.planes[4]; panel: panel }
      PlaneLayer { id: layer6; slot: 6; plane: root.planes[5]; panel: panel }
      PlaneLayer { id: layer7; slot: 7; plane: root.planes[6]; panel: panel }
      PlaneLayer { id: layer8; slot: 8; plane: root.planes[7]; panel: panel }
      LayerTexture { id: baseTexture; grid: baseGrid; used: true }
      // The nebula's relief and its dust, small enough to hold whole: 1/16
      // and 1/64 of the image.
      Image {
        id: reliefImage
        visible: false
        source: root.reliefSource ? Util.fileUrl(root.reliefSource) : ""
        asynchronous: true
        smooth: true
        mipmap: false
      }
      Image {
        id: dustImage
        visible: false
        source: root.dustSource ? Util.fileUrl(root.dustSource) : ""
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
        property real gamma: 1 + root.blacks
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
        visible: root.layered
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
        sourceItem: root.layered ? occupancyPass : null
        hideSource: true
        live: true
        smooth: false
        textureSize: Qt.size(panel.planeTexels.x / 16, panel.planeTexels.y / 16)
      }

      // The screen as a mesh of 16 px cells: the vertex shader marks, at
      // each corner, which planes have light near it.
      readonly property size meshCells: Qt.size(Math.max(1, Math.ceil(screenW / 16)), Math.max(1, Math.ceil(screenH / 16)))

      // The one pass that reaches the screen, once per redraw. An unused
      // sampler repeats the base; the shader skips it. Nothing else may be
      // redrawn per frame: Qt Quick follows every update of an offscreen
      // texture with a second, identical frame, which doubles the cost.
      ShaderEffect {
        id: screenPass
        anchors.fill: parent
        property var base: baseTexture
        property var ready: readyTexture
        property var occupied: root.layered ? occupiedTexture : baseTexture
        property var reliefMap: relief
        property vector2d meshCells: Qt.vector2d(panel.meshCells.width, panel.meshCells.height)
        mesh: GridMesh { resolution: root.layered ? panel.meshCells : Qt.size(1, 1) }
        vertexShader: Qt.resolvedUrl("drift.vert.qsb")
        property var relief: root.reliefAmount > 0 && reliefImage.status === Image.Ready ? reliefImage : baseTexture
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
        property vector2d screen: Qt.vector2d(panel.screenW, panel.screenH)
        property vector2d baseSize: baseGrid.texels
        property real reliefAmount: root.reliefAmount > 0 && reliefImage.status === Image.Ready ? root.reliefAmount : 0
        property real dustOn: root.dustSource && dustImage.status === Image.Ready ? 1 : 0
        property vector2d levelSize: Qt.vector2d(panel.level.width, panel.level.height)
        property vector2d wrapSize: Qt.vector2d(root.wrap.cols * panel.tile, root.wrap.rows * panel.tile)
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
    }
  }

  // The screens that don't drift, when they are to show a still.
  Variants {
    id: stills
    model: root.ruleSet && root.present && root.stillSource !== ""
      ? Quickshell.screens.filter(function(s) { return root.driftNames.indexOf(s.name) < 0 }) : []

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
      visible: ready && root.switchedOn
      WlrLayershell.namespace: "omadrift"
      WlrLayershell.layer: WlrLayer.Background
      WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
      mask: Region {}

      onVisibleChanged: root.shownStills += visible ? 1 : -1
      Component.onDestruction: if (visible) root.shownStills -= 1

      readonly property real dpr: modelData.devicePixelRatio > 0 ? modelData.devicePixelRatio : 1
      readonly property int screenW: Math.ceil(modelData.width * dpr)
      readonly property int screenH: Math.ceil(modelData.height * dpr)
      readonly property bool glow: root.elsewhere === "glow"
      // The glow is the picture decoded small, blurred and dimmed once, and
      // stretched over the screen.
      readonly property int glowW: 192
      readonly property int glowH: Math.max(1, Math.round(glowW * modelData.height / Math.max(1, modelData.width)))

      // The part of that tile that is picture, not the mosaic's empty border.
      readonly property rect glowClip: {
        var c = root.content, i = root.info
        if (!i || !c || !(c.width > 0 && c.height > 0)) return Qt.rect(0, 0, 0, 0)
        var s = Math.pow(2, Math.floor(Math.log2(i.tileSize)) - Drift.maxLevel(i.width, i.height))
        return Qt.rect(Math.floor(c.x * s), Math.floor(c.y * s), Math.ceil(c.width * s), Math.ceil(c.height * s))
      }

      Image {
        id: picture
        anchors.centerIn: parent
        width: still.glow ? still.glowW : still.width
        height: still.glow ? still.glowH : still.height
        // Stretched a little past the screen: a blur fades out at its edges.
        scale: still.glow && still.width > 0 ? 1.3 * still.width / still.glowW : 1
        sourceClipRect: still.glow && still.glowClip.width > 0 ? still.glowClip : undefined
        source: Util.fileUrl(root.stillSource)
        sourceSize: still.glow ? undefined : Qt.size(still.screenW, still.screenH)
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        cache: false
        smooth: true
        onStatusChanged: {
          if (status === Image.Ready) still.ready = true
          else if (status === Image.Error) { still.ready = false; console.warn("omadrift: can't show " + source) }
        }
        layer.enabled: still.glow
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

    WatchedFile { id: indexFile; path: layer.on && layer.plane.index ? layer.plane.index : "" }
    // "" when the plane has every tile (no index); null until the index is read.
    readonly property var present: {
      if (!on) return null
      if (!plane.index) return ""
      try {
        var j = JSON.parse(indexFile.text || "null")
        var s = j && j.levels ? j.levels[String(panel.levelNumber)] : null
        return typeof s === "string" ? s : null
      } catch (e) { return null }
    }

    TileGrid {
      id: planeGrid
      tiles: layer.on && layer.present !== null ? layer.plane.tiles : ""
      present: layer.present || ""
      wrapCols: layer.panel ? layer.panel.wrap.cols : 0
      wrapRows: layer.panel ? layer.panel.wrap.rows : 0
      format: layer.panel ? layer.panel.format : "jpg"
      level: layer.panel ? layer.panel.level : ({ width: 1, height: 1, cols: 1, rows: 1 })
      tile: layer.panel ? layer.panel.tile : 512
      dpr: layer.panel ? layer.panel.dpr : 1
      screenW: layer.panel ? layer.panel.screenW : 0
      screenH: layer.panel ? layer.panel.screenH : 0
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
    // Which tiles exist, '1' or '0' row by row across the level; "" for all.
    property string present: ""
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
        readonly property bool inside: tileCol < grid.level.cols && tileRow < grid.level.rows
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
