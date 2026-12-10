import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Right-click menu for the drifting background, laid out like the agents
// panel: a control row, two columns of choices with dim tags, a key-hint
// footer. Every choice is written straight to the drift's settings file and
// takes effect at once.
KeyboardPanel {
  id: root
  required property var drift

  readonly property color foreground: bar ? bar.foreground : Commons.Color.popups.text
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property color dim: Qt.darker(foreground, 1.55)

  // Each side of the menu is a list of sections; the keyboard cursor walks a
  // side's rows straight through, section after section. Every row carries a
  // tooltip saying what choosing it does.
  readonly property var leftSections: [
    { key: "speed", heading: "Speed", options: [
      { value: 0, label: "Still", tip: "The view holds where it is. With depth on, the stars still shift a little." },
      { value: 1, label: "Barely", tip: "The slowest pan: you have to watch for it." },
      { value: 2, label: "Slow", tip: "The usual pace: you notice it has moved, not that it is moving." },
      { value: 4, label: "Steady", tip: "Plainly moving, still calm." },
      { value: 8, label: "Brisk", tip: "The fastest pan, and the easiest way to see the depth." } ] },
    { key: "depth", heading: "Depth", options: [
      { value: 0, label: "Flat", tip: "One layer: the picture as it was taken, nothing shifts." },
      { value: 1, label: "True", tip: "Stars shift against the nebula about as far as their distances would make them. The distances are approximate." },
      { value: 1.5, label: "Deeper", tip: "The same shift, exaggerated one and a half times." },
      { value: 2.5, label: "Deepest", tip: "Exaggerated two and a half times: the easiest to see." } ] }
  ]
  readonly property var rightSections: [
    { key: "zoom", heading: "Zoom", options: [
      { value: 1, label: "Full detail", tip: "Every pixel of the image, one to one. Needs the full-detail tiles (setup --full)." },
      { value: 0.5, label: "Half", tip: "Half size: sharp, with more of the nebula on screen." },
      { value: 0.25, label: "Quarter", tip: "A wider view, with larger shapes and fewer single stars." },
      { value: 0.125, label: "Eighth", tip: "The widest view: whole clouds at once." } ] },
    { key: "blacks", heading: "Blacks", options: [
      { value: 0, label: "As shot", tip: "The image's own levels." },
      { value: 0.3, label: "A little deeper", tip: "Darkens the dark sky a little; bright nebula and stars barely change." },
      { value: 0.6, label: "Deeper", tip: "A darker sky, so windows and text stand out more." },
      { value: 1, label: "Deepest", tip: "The darkest sky: the nebula glows out of near black." } ] },
    { key: "quality", heading: "Quality", options: [
      { value: "full", label: "Full", tip: "Redraws on every frame the display shows. The smoothest, and the most power." },
      { value: "balanced", label: "Balanced", tip: "Redraws about 60 times a second." },
      { value: "efficient", label: "Efficient", tip: "Redraws only as often as the motion needs." },
      { value: "light", label: "Light", tip: "As Efficient, with depth off: the least power." } ] }
  ]
  // With more than one monitor: which of them drift, and what the rest show.
  readonly property var monitorSections: drift.monitors.length < 2 ? [] : [
    { key: "screens", heading: "Screens", options: drift.monitors.map(function(m) {
      return { value: m.name, label: m.name, size: m.size,
               tip: "Drift on this screen, or not. One screen always drifts." } }) },
    { key: "elsewhere", heading: "Other screens", options: [
      { value: "wallpaper", label: "Usual wallpaper", tip: "Screens that don't drift keep your usual wallpaper." },
      { value: "glow", label: "Soft glow", tip: "A dim, soft blur of the image's colours: quiet, and it goes with the drift." },
      { value: "photo", label: "Photo", tip: "A still from the Roman telescope's first images. Choose it again for the next one." } ] }
  ]
  readonly property var sides: [leftSections.concat(monitorSections), rightSections]

  // Keyboard cursor: a side (0 left, 1 right) and a row down that side.
  property bool cursorActive: false
  property int cursorSide: 0
  property int cursorRow: 0

  owner: root
  focusTarget: keys
  contentWidth: fittedContentWidth(Style.space(520))
  contentHeight: fittedContentHeight(column.implicitHeight)

  function close() { open = false }
  function toggle() { open = !open }
  onOpenChanged: {
    drift.watching = open
    cursorActive = false
  }

  function settingValue(key) { return drift[key] }

  // The option nearest the current setting: exact for the values offered
  // here, and still sensible for one set by hand in the file.
  function isCurrent(section, index) {
    if (section.key === "screens") return drift.driftNames.indexOf(section.options[index].value) >= 0
    if (section.key === "elsewhere") return section.options[index].value === drift.elsewhere
    return index === currentIndex(section)
  }
  function currentIndex(section) {
    var value = settingValue(section.key), options = section.options, best = 0
    if (section.key === "quality") {
      for (var q = 0; q < options.length; q++) if (options[q].value === value) return q
      return 1
    }
    for (var i = 1; i < options.length; i++) {
      if (distance(section.key, options[i].value, value) < distance(section.key, options[best].value, value)) best = i
    }
    return best
  }
  function distance(key, a, b) {
    // Speed and zoom compare by ratio, depth and blacks by difference.
    if (key === "speed" && (a === 0 || b === 0)) return a === b ? 0 : Infinity
    if (key === "speed" || key === "zoom") return Math.abs(Math.log(a / b))
    return Math.abs(a - b)
  }

  function rowCount(side) {
    var n = 0
    for (var i = 0; i < sides[side].length; i++) n += sides[side][i].options.length
    return n
  }
  function rowStart(side, sectionIndex) {
    var n = 0
    for (var i = 0; i < sectionIndex; i++) n += sides[side][i].options.length
    return n
  }
  function rowAt(side, row) {
    var sections = sides[side]
    for (var i = 0; i < sections.length; i++) {
      if (row < sections[i].options.length) return { section: sections[i], option: sections[i].options[row] }
      row -= sections[i].options.length
    }
    return null
  }
  function choose(side, row) {
    var at = rowAt(side, row)
    if (!at || !enabledOption(at.section, at.option)) return
    if (at.section.key === "screens") { drift.toggleScreen(at.option.value); return }
    if (at.section.key === "elsewhere") { drift.chooseElsewhere(at.option.value); return }
    var patch = {}
    patch[at.section.key] = at.option.value
    drift.set(patch)
  }
  function enabledOption(section, option) {
    if (section.key === "screens") return true
    if (section.key === "elsewhere") return option.value !== "photo" || drift.photos.length > 0
    if (section.key === "zoom") return option.value <= drift.maxZoom
    if (section.key !== "depth" || option.value === 0) return true
    return drift.layersAvailable && drift.quality !== "light"
  }
  function move(dx, dy) {
    if (!cursorActive) {
      cursorActive = true
      cursorRow = rowStart(cursorSide, 0) + currentIndex(sides[cursorSide][0])
      return
    }
    if (dx !== 0) {
      cursorSide = dx > 0 ? 1 : 0
      cursorRow = Math.min(cursorRow, rowCount(cursorSide) - 1)
    }
    if (dy !== 0) {
      // Step over rows that can't be chosen; stay put if none is left that way.
      var last = rowCount(cursorSide) - 1
      for (var row = cursorRow + dy; row >= 0 && row <= last; row += dy) {
        var at = rowAt(cursorSide, row)
        if (at && enabledOption(at.section, at.option)) { cursorRow = row; break }
      }
    }
  }

  function tagFor(section, option) {
    if (section.key === "screens") {
      var size = option.size && option.size.length === 2 ? option.size[0] + "×" + option.size[1] + " · " : ""
      if (drift.driftNames.indexOf(option.value) >= 0) return size + "drifting"
      return size + (drift.elsewhere === "glow" ? "soft glow" : drift.elsewhere === "photo" && drift.photo ? "photo" : "wallpaper")
    }
    if (section.key === "elsewhere") {
      if (option.value === "glow") return "the image, blurred"
      if (option.value !== "photo") return ""
      if (drift.photos.length === 0) return "needs setup"
      return drift.elsewhere === "photo" && drift.photo ? drift.photo.title : drift.photos.length + " to choose from"
    }
    if (section.key === "speed") {
      if (option.value === 0) return drift.depth > 0 ? "view holds, depth moves" : "nothing moves"
      var cross = drift.crossSecondsAt(option.value, drift.zoom)
      return option.value + " px/s" + (cross > 0 ? " · across in " + drift.duration(cross) : "")
    }
    if (section.key === "zoom") return option.value > drift.maxZoom ? "needs setup --full" : drift.widthShare(option.value)
    if (section.key === "depth") {
      if (option.value === 0) return "one layer"
      if (!drift.layersAvailable) return "needs make-layers"
      if (drift.quality === "light") return "off in Light"
      var cross = drift.nearestCrossSeconds(option.value)
      return "×" + option.value + (cross > 0 ? " · nearest in " + Math.round(cross) + " s" : "")
    }
    if (section.key === "blacks") return drift.skyShare(option.value)
    if (section.key === "quality") return drift.qualityTag(option.value)
    return ""
  }

  PanelKeyCatcher {
    id: keys
    anchors.fill: parent
    onMoveRequested: function(dx, dy) { root.move(dx, dy) }
    onActivateRequested: if (root.cursorActive) root.choose(root.cursorSide, root.cursorRow)
    onCloseRequested: root.close()
    onTextKey: function(t) {
      if (t === "o" || t === "O") root.drift.toggle()
      else if (t === "w" || t === "W") root.drift.set({ behindWindows: !root.drift.behindWindows })
    }

    Column {
      id: column
      width: parent.width
      spacing: Style.space(12)

      // ---------- Control row ----------
      RowLayout {
        width: parent.width
        spacing: Style.spacing.lg

        Button {
          iconText: "󰧸"
          text: root.drift.on ? "Drift on" : "Drift off"
          selected: root.drift.on
          bordered: true
          foreground: root.foreground
          fontFamily: root.fontFamily
          fontSize: Style.font.body
          tooltipText: root.drift.on ? "Show the still wallpaper instead (o)" : "Start drifting (o)"
          onClicked: root.drift.toggle()
        }

        Text {
          Layout.fillWidth: true
          textFormat: Text.PlainText
          text: root.drift.summary
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          elide: Text.ElideRight
        }

        Button {
          text: "Behind windows"
          selected: root.drift.behindWindows
          bordered: true
          foreground: root.foreground
          fontFamily: root.fontFamily
          fontSize: Style.font.bodySmall
          horizontalPadding: Style.spacing.md
          tooltipText: root.drift.behindWindows
            ? "Hold still while windows cover the desktop (w)"
            : "Keep drifting under tiled windows too; costs a redraw every frame there (w)"
          onClicked: root.drift.set({ behindWindows: !root.drift.behindWindows })
        }
      }

      PanelSeparator { foreground: root.foreground }

      // Nothing to show until the tiles are fetched.
      Text {
        visible: root.drift.noImage
        width: parent.width
        wrapMode: Text.WordWrap
        textFormat: Text.PlainText
        text: "The image's tiles are not on this machine yet. In a terminal, run:\n~/.config/omarchy/plugins/mr-bad-look.omadrift/setup"
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
      }

      // ---------- Two columns: speed and depth | zoom, blacks and quality ----------
      Row {
        id: body
        width: parent.width
        spacing: Style.space(20)
        readonly property real half: (width - spacing) / 2

        Repeater {
          model: root.sides.length

          Column {
            id: sideColumn
            required property int index
            readonly property int side: index
            width: body.half
            spacing: Style.space(14)

            Repeater {
              model: root.sides[sideColumn.side].length

              OptionSection {
                required property int index
                width: sideColumn.width
                side: sideColumn.side
                sectionIndex: index
                section: root.sides[sideColumn.side][index]
              }
            }
          }
        }
      }

      // The plugin's name, quietly, and the image's own credit. While the
      // keyboard cursor is on a row, what that row does shows here instead
      // (the pointer gets a tooltip); the space stays the credit's, so the
      // menu keeps its height.
      Item {
        id: foot
        width: parent.width
        implicitHeight: Math.max(creditText.implicitHeight, tipText.implicitHeight)
        readonly property var at: root.cursorActive ? root.rowAt(root.cursorSide, root.cursorRow) : null
        readonly property string tip: at && at.option.tip ? at.option.tip : ""

        Text {
          id: creditText
          width: parent.width
          opacity: foot.tip === "" ? 1 : 0
          textFormat: Text.PlainText
          text: "Omadrift" + (root.drift.credit !== "" ? " · " + root.drift.credit : "")
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          horizontalAlignment: Text.AlignHCenter
          wrapMode: Text.WordWrap
        }
        Text {
          id: tipText
          width: parent.width
          anchors.verticalCenter: parent.verticalCenter
          visible: foot.tip !== ""
          textFormat: Text.PlainText
          text: foot.tip
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          horizontalAlignment: Text.AlignHCenter
          wrapMode: Text.WordWrap
        }
      }

      Text {
        width: parent.width
        topPadding: Style.space(2)
        textFormat: Text.PlainText
        text: "j/k move · h/l column · Enter choose · o on/off · w behind windows · Esc close"
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        horizontalAlignment: Text.AlignHCenter
        elide: Text.ElideRight
      }
    }
  }

  component OptionSection: Column {
    id: sectionColumn
    property int side: 0
    property int sectionIndex: 0
    property var section: ({ key: "", heading: "", options: [] })
    readonly property int firstRow: root.rowStart(side, sectionIndex)
    spacing: Style.space(6)

    Text {
      textFormat: Text.PlainText
      text: sectionColumn.section.heading
      color: root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.body
      font.bold: true
      topPadding: Math.ceil(Style.font.body * 0.15)
    }

    Repeater {
      model: sectionColumn.section.options

      OptionRow {
        required property var modelData
        required property int index
        width: sectionColumn.width
        label: modelData.label
        tag: root.tagFor(sectionColumn.section, modelData)
        tip: modelData.tip || ""
        checkBox: sectionColumn.section.key === "screens"
        usable: root.enabledOption(sectionColumn.section, modelData)
        current: root.isCurrent(sectionColumn.section, index)
        hasCursor: root.cursorActive && root.cursorSide === sectionColumn.side
          && root.cursorRow === sectionColumn.firstRow + index
        onActivated: {
          root.cursorSide = sectionColumn.side
          root.cursorRow = sectionColumn.firstRow + index
          root.choose(sectionColumn.side, sectionColumn.firstRow + index)
        }
      }
    }
  }

  component OptionRow: CursorSurface {
    id: row
    property string label: ""
    property string tag: ""
    property string tip: ""
    property bool checkBox: false
    // Not `enabled`: a row that can't be chosen still shows its tooltip.
    property bool usable: true
    signal activated()
    foreground: root.foreground
    opacity: usable ? 1 : 0.4
    implicitHeight: Math.max(Style.spacing.controlHeight, name.implicitHeight + Style.spacing.controlPaddingY * 2)
    Accessible.role: checkBox ? Accessible.CheckBox : Accessible.RadioButton
    Accessible.name: label + (tag ? ": " + tag : "")
    Accessible.description: tip
    Accessible.checkable: true
    Accessible.checked: current
    Accessible.onPressAction: if (usable) activated()

    // The setting in use, marked like the agents panel's selected row.
    Rectangle {
      visible: row.current
      width: Style.space(2)
      radius: width / 2
      anchors.left: parent.left
      anchors.top: parent.top
      anchors.bottom: parent.bottom
      anchors.topMargin: Style.space(5)
      anchors.bottomMargin: Style.space(5)
      color: Commons.Color.accent
    }

    Text {
      id: name
      anchors.left: parent.left
      anchors.leftMargin: Style.spacing.rowPaddingX
      anchors.right: tagText.left
      anchors.rightMargin: Style.spacing.labelGap
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: row.label
      color: root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.body
      elide: Text.ElideRight
    }

    Text {
      id: tagText
      anchors.right: parent.right
      anchors.rightMargin: Style.spacing.rowPaddingX
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: row.tag
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
    }

    // Greyed rows keep their tooltip: it says what they would do.
    MouseArea {
      id: mouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: row.usable ? Qt.PointingHandCursor : Qt.ArrowCursor
      onClicked: if (row.usable) row.activated()
    }

    // Under the row, so the row itself and the ones above stay readable.
    PanelToolTip {
      visible: row.tip !== "" && mouse.containsMouse
      text: row.tip
      fontFamily: root.fontFamily
      width: Math.min(implicitWidth, row.width - Style.spacing.rowPaddingX)
      x: Style.spacing.rowPaddingX
      y: row.height + Style.space(2)
    }
  }
}
