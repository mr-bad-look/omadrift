import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import "Drift.js" as Drift

// Omadrift's settings file, for the bar button and the picker to read and
// edit: ~/.config/omadrift/config.json, which the service (Service.qml)
// follows live. Without the file the service runs on its defaults, and the
// first change made here writes one.
Item {
  id: root

  readonly property string configPath: Quickshell.env("HOME") + "/.config/omadrift/config.json"

  property var config: null
  readonly property bool installed: config !== null
  readonly property bool on: !installed || config.enabled !== false
  readonly property bool behindWindows: installed && config.behindWindows === true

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
  // last reading: the bar button (one per monitor) and the picker each hold a
  // copy of this state, and any of them may have just changed the file. The
  // write goes through `sh` rather than FileView.setText, which silently
  // skips a write whose text matches what that FileView wrote last, even when
  // the file has changed since, so turning the drift back on did nothing.
  property string pendingText: ""
  function fresh() {
    if (!saver.running && pendingText === "") { file.reread(); load() }
    return root.config || {}
  }
  function write(next) {
    root.config = next
    pendingText = JSON.stringify(next, null, 2) + "\n"
    save()
  }
  // A change to settings that every screen shares.
  function set(patch) {
    var next = Object.assign({}, fresh())
    for (var key in patch) next[key] = patch[key]
    write(next)
  }
  // A change for one screen, or with "" for every screen (Drift.withSettings),
  // given the names of the screens connected.
  function change(screen, patch, connected) {
    write(Drift.withSettings(fresh(), connected, screen, patch))
  }
  function toggle() {
    fresh()
    set({ enabled: !root.on })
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
    }
  }
}
