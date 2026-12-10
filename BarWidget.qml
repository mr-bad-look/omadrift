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
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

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
