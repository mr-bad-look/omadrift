import QtQuick
import Quickshell.Io
import qs.Commons
import qs.Ui

// The bar button: left-click turns the drift on or off, right-click opens
// its menu (speed, depth, zoom, blacks, quality, screens). The menu also opens
// with `omarchy-shell omadrift.menu toggle`, for a key binding.
BarWidget {
  id: root
  moduleName: "mr-bad-look.omadrift"
  // The bar gives a widget room by its implicit size. On a top or bottom bar
  // the button is one icon slot wide and as tall as the bar; on a left or
  // right bar it is as wide as the bar and one icon slot long.
  implicitWidth: root.vertical ? root.barSize : button.implicitWidth
  implicitHeight: root.vertical ? button.implicitHeight : root.barSize

  DriftState { id: driftState }
  DriftMenu { id: menu; anchorItem: root; bar: root.bar; drift: driftState }

  IpcHandler {
    target: "omadrift.menu"
    function toggle(): void { menu.toggle() }
    function open(): void { menu.open = true }
    function close(): void { menu.open = false }
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰧸"
    centerFigures: false
    dimmed: !driftState.on
    tooltipText: "Omadrift · drifting background · " + (driftState.on ? "On" : "Off")
      + "\nLeft-click: turn " + (driftState.on ? "off" : "on") + " · Right-click: speed, depth and more"
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) menu.toggle()
      else if (mouseButton === Qt.LeftButton) driftState.toggle()
    }
  }
}
