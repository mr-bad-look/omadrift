import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import "Drift.js" as Drift

// The drifting background's settings and, while its menu is open, what it is
// doing. The settings are ~/.config/omadrift/config.json, which the service
// (Service.qml) follows live; this only reads and edits that file. Without
// the file the service runs on its defaults, and the first change made here
// writes one.
Item {
  id: root

  readonly property string configPath: Quickshell.env("HOME") + "/.config/omadrift/config.json"

  property var config: null
  readonly property bool installed: config !== null
  readonly property bool on: !installed || config.enabled !== false
  readonly property real speed: installed && typeof config.speed === "number" && config.speed >= 0 ? config.speed : 2
  readonly property real zoom: Math.min(maxZoom, installed && config.zoom > 0 ? Number(config.zoom) : 0.5)
  // The finest zoom the tiles on this machine allow (1 with the full-detail tiles).
  readonly property real maxZoom: status && status.maxZoom > 0 ? status.maxZoom : 1
  // No image to show: the tiles have not been fetched yet.
  readonly property bool noImage: !!status && status.valid === false
  readonly property bool behindWindows: installed && config.behindWindows === true
  // How much real perspective is exaggerated (1 as it would be, 0 flat);
  // older settings kept pixels here (16 to 64), which the drift reads as 1.5.
  readonly property real depth: !installed || config.depth === undefined ? 1
    : !(config.depth > 0) ? 0 : config.depth > 4 ? 1.5 : Number(config.depth)
  readonly property real blacks: installed && config.blacks > 0 ? Number(config.blacks) : 0
  // How much to spend drawing it: "full", "balanced", "efficient" or "light".
  readonly property string quality: installed && ["full", "balanced", "efficient", "light"].indexOf(config.quality) >= 0 ? config.quality : "balanced"
  // Whether the depth layers (tools/make-layers) are there to use.
  readonly property bool layersAvailable: !!(status && status.layersAvailable)

  // Several monitors: the ones connected (name and size), which of them
  // drift, and what the others show ("wallpaper", "glow" or "photo"). The
  // lists change only when their contents do, so the menu's rows stay put
  // between polls.
  property var monitors: []
  property var photos: []
  readonly property var monitorNames: monitors.map(function(m) { return m.name })
  readonly property var driftNames: Drift.driftScreens(installed ? config.screens : undefined, monitorNames)
  readonly property string elsewhere: installed && ["glow", "photo"].indexOf(config.elsewhere) >= 0 ? config.elsewhere : "wallpaper"
  readonly property var photo: {
    if (photos.length === 0) return null
    for (var p of photos) if (installed && p.name === config.photo) return p
    return photos[0]
  }
  onStatusChanged: {
    var m = status && Array.isArray(status.monitors) ? status.monitors.map(function(s) { return { name: String(s.name), size: s.size } }) : []
    if (JSON.stringify(m) !== JSON.stringify(monitors)) monitors = m
    var p = status && Array.isArray(status.photos) ? status.photos : []
    if (JSON.stringify(p) !== JSON.stringify(photos)) photos = p
  }
  // Switch a screen's drift on or off; the last one drifting stays on.
  function toggleScreen(name) {
    var next = Drift.toggleScreen(installed ? config.screens : undefined, monitorNames, name)
    if (next !== null) set({ screens: next })
  }
  // What the other screens show. Choosing Photo again moves to the next one.
  function chooseElsewhere(value) {
    if (value !== "photo" || elsewhere !== "photo" || photos.length < 2) { set({ elsewhere: value }); return }
    var at = photo ? photos.indexOf(photo) : -1
    set({ elsewhere: "photo", photo: photos[(at + 1) % photos.length].name })
  }

  // `omarchy-shell omadrift status`, polled only while `watching`.
  property bool watching: false
  property var status: null
  readonly property var screen: status && status.screens && status.screens.length > 0 ? status.screens[0] : null
  // The image's title and credit line, from the running drift.
  readonly property string credit: {
    if (!status || typeof status.credit !== "string" || status.credit === "") return ""
    return (typeof status.title === "string" && status.title !== "" ? status.title + " · " : "") + status.credit
  }

  readonly property string summary: {
    if (!on) return "Off · showing the still"
    if (!screen) return noImage ? "No image yet" : "On"
    if (status.paused) return "Paused"
    if (root.speed === 0 && root.depth === 0) return "Still"
    if (screen.moving) return root.speed === 0 ? "Holding the view, depth moving" : "Moving"
    return "Holding still behind windows"
  }

  WatchedFile { id: file; path: root.configPath }
  Connections { target: file; function onTextChanged() { root.load() } }
  Component.onCompleted: load()

  // A read that finds the file empty or half-written keeps what we had, and
  // none is taken while our own save is on its way: it would put back the
  // file as it was a moment ago. The save re-reads once it lands.
  function load() {
    if (saver.running || pendingText !== "") return
    var text = String(file.text || "")
    if (text.trim() === "") return
    try {
      var parsed = JSON.parse(text)
      if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) root.config = parsed
    } catch (e) {}
  }

  // Every change starts from the file as it is now, not from this copy's
  // last reading: the bar and the tray drawer each hold a copy of this state,
  // and either may have just changed the file. The write goes through `sh`
  // rather than FileView.setText, which silently skips a write whose text
  // matches what that FileView wrote last, even when the file has changed
  // since, so turning the drift back on did nothing.
  property string pendingText: ""
  function set(patch) {
    if (!saver.running && pendingText === "") { file.reread(); load() }
    var next = Object.assign({}, root.config || {})
    for (var key in patch) next[key] = patch[key]
    root.config = next
    pendingText = JSON.stringify(next, null, 2) + "\n"
    save()
  }
  function save() {
    if (saver.running || pendingText === "") return
    // In place, not replaced, so the service's watch on the file holds.
    saver.command = ["sh", "-c", 'mkdir -p "$(dirname "$1")" && printf "%s" "$2" > "$1"', "sh", root.configPath, pendingText]
    pendingText = ""
    saver.running = true
  }
  Process {
    id: saver
    stderr: StdioCollector { onStreamFinished: if (text.trim()) console.warn("drift: saving settings: " + text.trim()) }
    onExited: {
      if (root.pendingText !== "") root.save()   // a change made while this one was being written
      else { file.reread(); root.load() }
      refreshSoon.restart()
    }
  }

  function toggle() {
    if (!saver.running && root.pendingText === "") { file.reread(); load() }
    set({ enabled: !root.on })
  }

  Process {
    id: probe
    command: ["omarchy-shell", "omadrift", "status"]
    stdout: StdioCollector {
      onStreamFinished: {
        try { root.status = JSON.parse(text) } catch (e) { root.status = null }
      }
    }
  }
  function refresh() { if (!probe.running) probe.running = true }
  Timer { interval: 2000; running: root.watching; repeat: true; triggeredOnStart: true; onTriggered: root.refresh() }
  Timer { id: refreshSoon; interval: 500; onTriggered: root.refresh() }

  // What the rows' tags say, worked out from the running drift's own figures
  // for its current speed and zoom: crossing time goes as 1/speed, and the
  // image's width as the zoom.
  // Scaled from the zoom and speed the figures were taken at, which for a
  // moment after a change are not yet the ones set.
  function areaWidthAt(zoom) {
    var at = status && status.zoom > 0 ? status.zoom : root.zoom
    return status && status.area ? status.area.width * zoom / at : 0
  }
  function crossSecondsAt(speed, zoom) {
    var at = status && status.speed > 0 ? status.speed : 0
    if (!(speed > 0) || !(at > 0) || !screen || !(screen.crossSeconds > 0) || !status.area) return 0
    var travelNow = status.area.width - screen.size[0]
    var travel = areaWidthAt(zoom) - screen.size[0]
    if (travelNow <= 0 || travel <= 0) return 0
    return screen.crossSeconds * (at / speed) * (travel / travelNow)
  }
  function duration(seconds) {
    if (!(seconds > 0)) return "still"
    if (seconds < 3600) return Math.max(1, Math.round(seconds / 60)) + " min"
    return (Math.round(seconds / 360) / 10) + " h"
  }
  // How much darker a typical patch of dark sky (about 16% grey) gets.
  function skyShare(blacks) {
    if (!(blacks > 0)) return "sky at 100%"
    return "sky at " + Math.round(100 * Math.pow(0.16, blacks)) + "%"
  }
  // How long the nearest stars take to cross the screen at an exaggeration,
  // at the current speed: they slide at (1 + exaggeration x their rate) times
  // the pan.
  function nearestCrossSeconds(exaggeration) {
    if (!(root.speed > 0) || !screen || !status || !Array.isArray(status.planes)) return 0
    var top = 0
    for (var p of status.planes) top = Math.max(top, Math.abs(Number(p.rate) || 0))
    // With depth flat no layer is loaded, so there is no rate to go by.
    if (!(top > 0)) return 0
    return screen.size[0] / (root.speed * (1 + exaggeration * top))
  }
  // What a quality preset draws: frames a second on this display.
  function qualityTag(quality) {
    var refresh = screen && screen.refresh > 0 ? screen.refresh : 0
    var sixty = refresh > 0 ? refresh / Math.max(1, Math.floor(refresh / 60 + 0.05)) : 60
    if (quality === "full") return refresh > 0 ? Math.round(refresh) + " fps" : "every frame"
    if (quality === "balanced") return Math.round(sixty) + " fps"
    // Efficient and Light redraw as often as the motion needs: the rate in
    // use when it is the preset chosen, the range otherwise.
    var rate = quality === root.quality && screen && screen.fps > 0 ? Math.round(screen.fps) + " fps now" : "20–60 fps"
    return rate + (quality === "light" ? " · no depth" : "")
  }
  function widthShare(zoom) {
    var w = areaWidthAt(zoom)
    if (!screen || !(w > 0)) return ""
    return Math.min(100, Math.round(100 * screen.size[0] / w)) + "% of width"
  }
}
