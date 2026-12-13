import QtQuick
import QtQuick.Effects
import QtQuick.Shapes
import Quickshell
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Drift.js" as Drift

// Omadrift's picker, laid out like Omarchy's own for themes and backgrounds:
// a row of slanted pictures to page through, shown straight over the desktop.
// Under it, every connected screen in miniature, showing what it would look
// like with the picture in the middle, and the drift's settings.
//
// A choice goes to every screen, or to the one picked in the miniatures. A
// picture is shown on Enter (or a click on it); a setting takes effect at once.
// Everything is written to ~/.config/omadrift/config.json, which the service
// follows live.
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
    selectShown()
    opened = true
  }
  function close() { opened = false }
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
  onScreenNamesChanged: if (target !== "" && screenNames.indexOf(target) < 0) target = ""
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
    target = target === name || screenNames.length < 2 ? "" : name
    if (!browsing) selectShown()
  }
  function nextScreen(step) {
    if (screenNames.length < 2) return
    var all = [""].concat(screenNames)
    target = all[(all.indexOf(target) + step + all.length) % all.length]
    if (!browsing) selectShown()
  }

  // ---------- Pictures ----------

  readonly property string usualWallpaper: Quickshell.env("HOME") + "/.local/state/omarchy/current/background"
  readonly property var groupNames: ({ roman: "Roman Space Telescope", hubble: "Hubble Space Telescope",
                                       webb: "Webb Space Telescope", classic: "Spaceflight", aerospace: "Flight" })
  readonly property var entries: {
    var out = []
    if (!service) return out
    for (var image of service.images) {
      out.push({ key: "drift:" + image.name, kind: "drift", name: image.name, title: image.title,
                 line: "Drifts" + (image.layers ? ", with depth" : "") + (image.telescope ? " · " + image.telescope : ""),
                 credit: image.credit, thumb: image.thumbPath, here: image.here, zoom: image.zoom, download: image.download,
                 content: image.content })
    }
    for (var photo of service.photos) {
      out.push({ key: "photo:" + photo.name, kind: "photo", name: photo.name, title: photo.title,
                 line: "Still" + (groupNames[photo.group] ? " · " + groupNames[photo.group] : ""),
                 credit: photo.credit, thumb: service.share + "photos/" + (photo.thumb || photo.file), here: true,
                 whole: photo.fit === "whole" })
    }
    out.push({ key: "glow", kind: "glow", name: "", title: "Soft glow", line: "A dim, soft wash of the drift image's colours",
               credit: "", thumb: "", here: true })
    out.push({ key: "wallpaper", kind: "wallpaper", name: "", title: "Usual wallpaper", line: "Leave the screen to Omarchy's own background",
               credit: "", thumb: usualWallpaper, here: true })
    return out
  }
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
  function indexOfKey(key) {
    for (var i = 0; i < entries.length; i++) if (entries[i].key === key) return i
    return -1
  }
  // Put what the target shows now in the middle.
  function selectShown() {
    var scene = targetScenes.length > 0 ? targetScenes[0] : null
    var i = scene ? indexOfKey(keyOf(scene)) : -1
    if (i >= 0) at = i
    browsing = false
  }
  function step(by) {
    if (entries.length === 0) return
    at = (at + by + entries.length) % entries.length
    browsing = true
  }
  // To the first picture of the next or the previous group (a change of kind
  // or of the line under the title).
  function stepGroup(by) {
    if (entries.length === 0) return
    var here = entries[at].line, i = at
    for (var n = 0; n < entries.length; n++) {
      i = (i + by + entries.length) % entries.length
      if (entries[i].line !== here) break
    }
    if (by < 0) { var line = entries[i].line; while (i > 0 && entries[i - 1].line === line) i-- }
    at = i
    browsing = true
  }
  // Whether every screen the choice is for shows this picture already.
  readonly property bool shownAlready: {
    if (!entry || targetScenes.length === 0) return false
    for (var s of targetScenes) if (keyOf(s) !== entry.key) return false
    return true
  }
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
  }

  // ---------- Settings ----------

  readonly property var rows: [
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
    { key: "switches", label: "", options: [
      { value: "on", label: "Drift on", tip: "Omadrift on or off for every screen. Off shows the usual wallpaper. (o)" },
      { value: "behindWindows", label: "Behind windows", tip: "Keep drifting under tiled windows too; costs a redraw every frame there. (w)" } ] }
  ]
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
    return row.options[index].value === "on" ? settings.on : settings.behindWindows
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
      else settings.set({ behindWindows: !settings.behindWindows })
      return
    }
    var patch = {}
    patch[row.key] = option.value
    settings.change(target, patch, screenNames)
  }
  // What a choice comes to, in figures, for the line under the settings.
  function figure(row, option) {
    if (!lead || lead.show !== "drift") return row.key === "switches" ? "" : "Nothing drifts on " + (target || "these screens") + "."
    if (row.key === "speed") return option.value === 0 ? "" : option.value + " pixels a second."
    if (row.key === "depth") {
      if (option.value === 0) return ""
      if (!lead.layersAvailable) return "This image has no depth layers."
      return lead.quality === "light" ? "Off while Quality is Light." : ""
    }
    if (row.key === "zoom") {
      if (option.value > lead.maxZoom) return "Needs the full-detail tiles (setup --full)."
      if (option.value < lead.minZoom) return "The image would no longer fill the screen."
      var area = lead.area
      return area && lead.zoom > 0 ? Math.min(100, Math.round(100 * lead.screenW / (area.width * option.value / lead.zoom))) + "% of the image's width on screen." : ""
    }
    if (row.key === "blacks") return option.value > 0 ? "Dark sky at " + Math.round(100 * Math.pow(0.16, option.value)) + "% of its brightness." : ""
    return ""
  }

  // ---------- Keyboard ----------
  //
  // Zone 0 is the row of pictures; zones 1 to 6 are the settings rows (row
  // index + 1). Left and right page through pictures or walk a row's choices,
  // up and down move between the pictures and the rows.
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
    if (zone === 0) {
      if (dx !== 0) step(dx)
      else if (dy > 0) enterRow(columns[0][0])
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
    if (zone === 0) show(entry)
    else choose(cursorRow, cursorOption)
  }
  function key(event) {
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
    else if (event.key === Qt.Key_PageDown) { zone = 0; stepGroup(1) }
    else if (event.key === Qt.Key_PageUp) { zone = 0; stepGroup(-1) }
    else if (event.key === Qt.Key_Home) { zone = 0; at = 0; browsing = true }
    else if (event.key === Qt.Key_End) { zone = 0; at = Math.max(0, entries.length - 1); browsing = true }
    else if (plain && text === "o") settings.toggle()
    else if (plain && text === "w") settings.set({ behindWindows: !settings.behindWindows })
    else if (plain && text === "a") { target = ""; if (!browsing) selectShown() }
    else if (plain && /^[1-9]$/.test(text) && Number(text) <= screenNames.length) pickScreen(screenNames[Number(text) - 1])
    else event.accepted = false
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
    return "←→ pictures · Enter show" + (screenNames.length > 1 ? " · Tab screen" : "") + " · ↓ settings · o on/off · Esc close"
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

    // A click of any button on the desktop around the picker closes it.
    MouseArea { anchors.fill: parent; acceptedButtons: Qt.AllButtons; onClicked: root.dismiss() }

    Item {
      id: stage
      anchors.centerIn: parent
      width: Math.min(window.width - window.u(48), window.u(1320))
      height: layout.height
      focus: true
      Keys.onPressed: function(event) { regain.tries = 0; root.key(event) }
      // The picker can lose the keyboard when a screen's background is
      // replaced under it (a window of this same shell coming or going). It
      // lets go and takes hold again at once, a few times at most; keys
      // pressed in that instant are missed.
      onActiveFocusChanged: if (!activeFocus && root.opened && !regain.running) regain.release()
      Timer {
        id: regain
        property int tries: 0
        property bool letGo: false
        interval: 30
        repeat: true
        function release() {
          if (tries >= 24) return
          tries++
          letGo = true
          window.shownKeyboardFocus = WlrKeyboardFocus.None
          start()
        }
        onTriggered: {
          if (letGo) {
            letGo = false
            window.shownKeyboardFocus = WlrKeyboardFocus.Exclusive
            stage.forceActiveFocus()
            interval = 120   // time for the keyboard to come back before trying again
            return
          }
          interval = 30
          stop()
          if (root.opened && !stage.activeFocus) release()
        }
      }
      Component.onCompleted: forceActiveFocus()
      Connections { target: root; function onOpenedChanged() { if (root.opened) stage.forceActiveFocus() } }

      Column {
        id: layout
        width: parent.width
        spacing: window.u(12)

        // ---------- The row of pictures ----------
        Item {
          id: carousel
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
              // How far from the middle, going round: the row has no ends
              // when there are pictures enough to fill both sides.
              readonly property int offset: {
                var n = root.entries.length, d = index - root.at
                if (n <= 2 * carousel.reach + 1) return d
                var half = Math.floor(n / 2)
                return ((d + half) % n + n) % n - half
              }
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
                  else { root.at = card.index; root.browsing = true }
                }
              }
            }
          }
        }

        // ---------- What the picture in the middle is ----------
        // On a plate of its own: the desktop behind it may be anything.
        Rectangle {
          id: caption
          anchors.horizontalCenter: parent.horizontalCenter
          width: Math.min(parent.width, Math.max(captionTitle.implicitWidth, captionLine.implicitWidth) + 2 * window.u(18))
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
                var where = root.target === "" ? (root.screenNames.length > 1 ? "every screen" : "") : root.target
                var state = root.shownAlready ? (where ? "Showing on " + where : "Showing now") : "Enter to show" + (where ? " on " + where : "")
                return e.line + (e.credit ? " · " + e.credit : "") + " · " + state
              }
              color: Commons.Color.imagePicker.text
              opacity: 0.85
              font.family: root.fontFamily
              font.pixelSize: Style.font.subtitle
              elide: Text.ElideMiddle
            }
          }
        }

        // ---------- The screens, and the settings ----------
        Rectangle {
          id: sheet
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
                  var g = s.modelData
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
                  // What it would show: the picture in the middle when this
                  // screen is one the choice is for, else what it shows now.
                  readonly property string shownKey: root.keyOf(scene)
                  readonly property var pending: root.browsing && included && root.entry && root.entry.here && root.entry.key !== shownKey ? root.entry : null
                  readonly property var showing: pending || root.entries[Math.max(0, root.indexOfKey(shownKey))] || null
                  x: desk.inset + Math.round((scene.modelData.x - desk.bounds.x) * desk.ratio)
                  y: Math.round((scene.modelData.y - desk.bounds.y) * desk.ratio)
                  width: Math.round(scene.modelData.width * desk.ratio) - window.u(4)
                  height: Math.round(scene.modelData.height * desk.ratio) - window.u(4)

                  Rectangle {
                    id: glass
                    anchors.fill: parent
                    color: "black"
                    radius: Style.cornerRadius > 0 ? window.u(4) : 0
                    clip: true

                    Picture {
                      anchors.fill: parent
                      entry: mini.showing
                      glowOf: root.thumbOfImage(mini.scene.plan.image)
                      load: root.opened
                      decodeWidth: window.u(640)
                      decodeHeight: window.u(396)
                      // A drift shows only part of its image: the part in view
                      // now, or the middle at the zoom it would start at.
                      region: mini.showing && mini.showing.kind === "drift" ? root.regionFor(mini.scene, mini.showing, mini.pending !== null, root.tick) : Qt.rect(0, 0, 1, 1)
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
                    border.width: mini.picked ? 2 : 1
                    border.color: mini.picked ? Commons.Color.accent
                      : Util.alpha(root.foreground, miniMouse.containsMouse ? 0.6 : 0.28)
                  }
                  // The change waiting for Enter.
                  Rectangle {
                    visible: mini.pending !== null
                    anchors { right: parent.right; top: parent.top; margins: window.u(5) }
                    width: window.u(7); height: width; radius: width / 2
                    color: Commons.Color.accent
                  }
                  MouseArea {
                    id: miniMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: root.scenes.length > 1 ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onClicked: root.pickScreen(mini.scene.name)
                  }
                  Text {
                    anchors { top: parent.bottom; topMargin: window.u(3); horizontalCenter: parent.horizontalCenter }
                    width: Math.max(parent.width, window.u(150))
                    horizontalAlignment: Text.AlignHCenter
                    textFormat: Text.PlainText
                    text: mini.scene.name + " · " + (settings.on ? (mini.showing ? mini.showing.title : "") : "off")
                    color: mini.picked ? root.foreground : root.dim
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
                text: root.scenes.length < 2 ? "This screen" : root.target === "" ? "All screens" : "Only " + root.target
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
                text: root.target === "" ? "Click a screen to set it on its own." : "Click it again for all."
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
            }

            PanelSeparator { foreground: root.foreground }

            // The settings: two columns of rows, each a label and its choices.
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
