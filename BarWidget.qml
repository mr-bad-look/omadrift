import QtQuick
import Quickshell.Io
import qs.Commons
import qs.Ui

// The bar button: left-click turns the drift on or off, right-click opens the
// picker (what each screen shows, and speed, depth, zoom, blacks, quality).
// The picker also opens with `omarchy-shell shell toggle mr-bad-look.omadrift`,
// for a key binding, whether or not this button is on the bar.
BarWidget {
  id: root
  moduleName: "mr-bad-look.omadrift"
  // The bar gives a widget room by its implicit size. On a top or bottom bar
  // the button is one icon slot wide and as tall as the bar; on a left or
  // right bar it is as wide as the bar and one icon slot long.
  implicitWidth: root.vertical ? root.barSize : button.implicitWidth
  implicitHeight: root.vertical ? button.implicitHeight : root.barSize

  DriftState { id: driftState }

  function picker(action) {
    var shell = root.bar ? root.bar.shell : null
    if (shell && typeof shell[action] === "function") shell[action](root.moduleName, "{}")
  }

  // The name the menu had before the picker; key bindings may still use it.
  IpcHandler {
    target: "omadrift.menu"
    function toggle(): void { root.picker("toggle") }
    function open(): void { root.picker("summon") }
    function close(): void { root.picker("hide") }
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰧸"
    centerFigures: false
    dimmed: !driftState.on
    tooltipText: "Omadrift · drifting background · " + (driftState.on ? "On" : "Off")
      + "\nLeft-click: turn " + (driftState.on ? "off" : "on") + " · Right-click: pictures and settings"
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) root.picker("toggle")
      else if (mouseButton === Qt.LeftButton) driftState.toggle()
    }
  }
}
