import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Commons as Commons
import qs.Ui

ColumnLayout {
  id: root

  property QtObject bar: null
  property var service: null
  property bool opened: false
  property string tab: "layouts"
  property string busDraft: ""
  property var flickable: null
  readonly property bool typing: busField.activeFocus

  readonly property color ink: bar ? bar.foreground : Commons.Color.foreground
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property var status: service ? service.status : null
  readonly property var layout: status && status.layout ? status.layout : ({ family: "unknown", panes: [], label: "Unknown" })
  readonly property var lighting: status && status.lighting ? status.lighting : ({})
  readonly property var paneSources: status && status.paneSources ? status.paneSources : ({})
  readonly property bool controlsEnabled: !!(service && !service.mutating)
  readonly property bool lightingWritable: controlsEnabled && lighting.power === 1 && !lighting.coresync
  readonly property bool paneSourcesEstimated: !!(status && (status.paneSourcesEstimated === true || (status.paneSources && status.paneSources.estimated === true)))
  readonly property bool colorHintVisible: {
    if (!root.status) return false
    if (root.lighting.coresync) return false
    if (root.lighting.power !== 1) return true
    return root.lighting.colorApplicable === false || !root.colorApplicable
  }
  readonly property bool colorApplicable: {
    if (root.lighting.colorApplicable === false) return false
    var current = root.lighting.color
    if (current === null || current === undefined) return false
    var n = Number(current)
    return isFinite(n) && n >= 0 && n <= 51 && n !== 0xFD && root.lighting.power === 1
  }
  readonly property bool colorControlsEnabled: lightingWritable && colorApplicable
  readonly property int colorSliderValue: {
    if (!root.colorApplicable) return 0
    var n = Number(root.lighting.color)
    if (!isFinite(n) || n < 0 || n > 51) return 0
    return n
  }
  readonly property var issues: {
    var list = []
    var seen = ({})
    function add(item) {
      if (!item || !item.message) return
      var key = String(item.message)
      if (seen[key]) return
      seen[key] = true
      list.push(item)
    }
    if (service && service.writeError)
      add({ code: "write", message: service.writeError, dismiss: true })
    if (service && service.diagnostics && service.diagnostics.issues) {
      for (var i = 0; i < service.diagnostics.issues.length; i++)
        add(service.diagnostics.issues[i])
    }
    if (service && service.lastError)
      add({ code: "error", message: service.lastError })
    return list
  }

  property bool cursorActive: false
  property int cursorRow: 0
  property int cursorCol: 0
  property int colorIndex: 0
  property var cursorItems: ({})

  onCursorRowsChanged: root.clampCursor()

  readonly property var layoutButtons: [
    { id: "single", label: "Single" },
    { id: "5050", label: "2-way 50/50" },
    { id: "219", label: "2-way 21:9" },
    { id: "uneven", label: "2-way uneven" },
    { id: "pbp", label: "2-way (last used)" },
    { id: "pip", label: "PIP" },
    { id: "3pbp-square", label: "3PBP square" },
    { id: "3pbp-502525", label: "3PBP 50/25/25" },
    { id: "3pbp-255025", label: "3PBP 25/50/25" },
    { id: "3pbp-252550", label: "3PBP 25/25/50" }
  ]
  readonly property var inputButtons: [
    { id: "dp", label: "DisplayPort", raw: 0x0F },
    { id: "hdmi1", label: "HDMI 1", raw: 0x11 },
    { id: "hdmi2", label: "HDMI 2", raw: 0x12 },
    { id: "hdmi3", label: "HDMI 3", raw: 0x32 }
  ]
  readonly property var paneInputButtons: [
    { id: "dp", label: "DP", raw: 0x10 },
    { id: "hdmi1", label: "HDMI 1", raw: 0x00 },
    { id: "hdmi2", label: "HDMI 2", raw: 0x01 },
    { id: "hdmi3", label: "HDMI 3", raw: 0x02 }
  ]
  readonly property var colorSwatches: [
    { id: 0, color: "#ff2a2a", name: "Red" },
    { id: 4, color: "#ff8a1a", name: "Orange" },
    { id: 8, color: "#f5e14a", name: "Yellow" },
    { id: 13, color: "#3dcc5a", name: "Green" },
    { id: 18, color: "#2aa8ff", name: "Blue" },
    { id: 24, color: "#e056c8", name: "Pink" },
    { id: 30, color: "#ffffff", name: "White" },
    { id: 39, color: "#7a1a1a", name: "Dark red" },
    { id: 51, color: "#202020", name: "Charcoal" }
  ]

  readonly property var cursorRows: {
    var rows = []
    function chunk(items, size) {
      var groups = []
      for (var i = 0; i < items.length; i += size)
        groups.push(items.slice(i, i + size))
      return groups
    }
    if (root.service && root.service.writeError)
      rows.push([{ kind: "dismiss", id: "dismiss" }])
    if (root.issues.length > 0)
      rows.push([{ kind: "bus", id: "bus" }])
    rows.push([{ kind: "tab", id: "layouts" }, { kind: "tab", id: "lighting" }])
    if (root.tab === "layouts") {
      var layouts = []
      for (var i = 0; i < root.layoutButtons.length; i++)
        layouts.push({ kind: "layout", id: root.layoutButtons[i].id, index: i })
      rows = rows.concat(chunk(layouts, 2))
      if (root.layout.family === "single" || root.layout.family === "unknown") {
        var inputs = []
        for (var s = 0; s < root.inputButtons.length; s++)
          inputs.push({ kind: "input", id: root.inputButtons[s].id })
        rows.push(inputs)
      }
      var panes = root.layout.panes || []
      for (var p = 0; p < panes.length; p++) {
        var paneRow = []
        for (var pi = 0; pi < root.paneInputButtons.length; pi++)
          paneRow.push({ kind: "pane", pane: panes[p], id: root.paneInputButtons[pi].id })
        rows.push(paneRow)
      }
      if (root.layout.family !== "single") {
        var audio = [{ kind: "audio", id: "0" }]
        if (root.layout.family === "3pbp") audio.push({ kind: "audio", id: "1" })
        audio.push({ kind: "audio", id: "2" })
        rows.push(audio)
      }
    } else {
      rows.push([{ kind: "lightPower", id: "off" }, { kind: "lightPower", id: "manual" }])
      var effects = []
      for (var e = 0; e < 6; e++)
        effects.push({ kind: "effect", id: String(e) })
      rows = rows.concat(chunk(effects, 2))
      if (root.colorApplicable) {
        var swatches = []
        for (var c = 0; c < root.colorSwatches.length; c++)
          swatches.push({ kind: "swatch", id: String(root.colorSwatches[c].id), index: c })
        rows.push(swatches)
        rows.push([{ kind: "slider", id: "color" }])
      }
    }
    return rows
  }

  spacing: Style.space(12)

  function paneTitle(paneId) {
    if (root.layout.family === "pip")
      return paneId === "left" ? "MAIN" : "PIP WINDOW"
    if (paneId === "left") return "LEFT / MAIN"
    if (paneId === "middle") return "MIDDLE"
    return "RIGHT"
  }

  function paneSourceLabel(paneId) {
    var labels = root.paneSources.labels || ({})
    var label = ""
    if (labels[paneId]) label = labels[paneId]
    else {
      var raw = root.paneSources[paneId]
      if (raw === null || raw === undefined) return "n/a"
      if (raw === 0x10) label = "DisplayPort"
      else if (raw === 0x00) label = "HDMI 1"
      else if (raw === 0x01) label = "HDMI 2"
      else if (raw === 0x02) label = "HDMI 3"
      else return "n/a"
    }
    if (root.paneSourcesEstimated && label !== "n/a")
      return label + " · last set"
    return label
  }

  function sourceActive(paneId, raw) {
    var v = root.paneSources[paneId]
    return v !== null && v !== undefined && Number(v) === Number(raw)
  }

  function singleInputActive(raw) {
    var v = root.status && root.status.input ? root.status.input.raw : null
    return v !== null && v !== undefined && Number(v) === Number(raw)
  }

  function colorHeader() {
    if (!root.colorApplicable) return "Color  ·  n/a"
    var current = Number(root.lighting.color)
    if (!isFinite(current) || current < 0 || current > 51) return "Color  ·  n/a"
    for (var i = 0; i < root.colorSwatches.length; i++) {
      if (root.colorSwatches[i].id === current)
        return "Color · " + root.colorSwatches[i].name
    }
    return "Color"
  }

  function cursorKey(kind, id, pane) {
    return String(kind) + ":" + String(pane || "") + ":" + String(id)
  }

  function rememberCursor(kind, id, item, pane) {
    root.cursorItems[root.cursorKey(kind, id, pane)] = item
  }

  function clampCursor() {
    if (!root.cursorRows || root.cursorRows.length === 0) {
      root.cursorRow = 0
      root.cursorCol = 0
      return
    }
    root.cursorRow = Math.max(0, Math.min(root.cursorRows.length - 1, root.cursorRow))
    var row = root.cursorRows[root.cursorRow] || []
    root.cursorCol = Math.max(0, Math.min(Math.max(0, row.length - 1), root.cursorCol))
  }

  function ensureCursorVisible(item) {
    if (!item || !root.flickable) return
    var flick = root.flickable
    var maxY = Math.max(0, flick.contentHeight - flick.height)
    if (maxY <= 0) return
    var margin = Style.space(6)
    var top = item.mapToItem(root, 0, 0).y
    var bottom = top + item.height
    if (top < flick.contentY + margin)
      flick.contentY = Math.max(0, Math.min(maxY, top - margin))
    else if (bottom > flick.contentY + flick.height - margin)
      flick.contentY = Math.max(0, Math.min(maxY, bottom + margin - flick.height))
  }

  function revealCursor() {
    var item = root.currentCursor()
    if (!item) return
    root.ensureCursorVisible(root.cursorItems[root.cursorKey(item.kind, item.id, item.pane)])
  }

  function isActiveLayout(id) {
    var cmd = root.layout.command
    var family = root.layout.family
    var last = root.service ? String(root.service.lastTwoWay || "") : ""
    if (family === "2pbp") {
      if (cmd === 0x03) return id === "5050"
      if (cmd === 0x04) return id === "219"
      if (cmd === 0x05) return id === "uneven"
      if (last === "5050" || last === "219" || last === "uneven" || last === "pbp")
        return id === last
      return false
    }
    var map = {
      single: 0x00, pip: 0x10, "3pbp-square": 0x06, "3pbp-502525": 0x07,
      "3pbp-255025": 0x08, "3pbp-252550": 0x09
    }
    return map[id] === cmd
  }

  function twoWayUnknown() {
    return root.layout.family === "2pbp"
      && root.layout.command === 0x01
      && !(root.service && root.service.lastTwoWay)
  }

  function currentCursor() {
    var row = root.cursorRows[root.cursorRow]
    if (!row || row.length === 0) return null
    return row[Math.max(0, Math.min(row.length - 1, root.cursorCol))]
  }

  function cursorHere(kind, id, pane) {
    if (!root.cursorActive) return false
    var item = root.currentCursor()
    if (!item || item.kind !== kind) return false
    if (pane && item.pane !== pane) return false
    return String(item.id) === String(id)
  }

  function pointCursor(kind, id, pane) {
    for (var r = 0; r < root.cursorRows.length; r++) {
      var row = root.cursorRows[r]
      for (var c = 0; c < row.length; c++) {
        var item = row[c]
        if (item.kind !== kind) continue
        if (pane && item.pane !== pane) continue
        if (String(item.id) !== String(id)) continue
        root.cursorActive = true
        root.cursorRow = r
        root.cursorCol = c
        root.revealCursor()
        return
      }
    }
  }

  function moveCursor(dx, dy) {
    if (!root.cursorActive) {
      root.cursorActive = true
      root.revealCursor()
      return
    }
    if (dy !== 0) {
      root.cursorRow = Math.max(0, Math.min(root.cursorRows.length - 1, root.cursorRow + dy))
      var next = root.cursorRows[root.cursorRow] || []
      root.cursorCol = Math.max(0, Math.min(Math.max(0, next.length - 1), root.cursorCol))
    } else if (dx !== 0) {
      var item = root.currentCursor()
      if (item && item.kind === "slider")
        root.nudgeColor(dx)
      else {
        var row = root.cursorRows[root.cursorRow] || []
        root.cursorCol = Math.max(0, Math.min(Math.max(0, row.length - 1), root.cursorCol + dx))
      }
    }
    root.revealCursor()
  }

  function activateCursor() {
    if (!root.cursorActive) {
      root.cursorActive = true
      return
    }
    var row = root.currentCursor()
    if (!row) return
    if (row.kind === "dismiss" && root.service) root.service.dismissWriteError()
    else if (row.kind === "bus") root.applyBus()
    else if (row.kind === "tab") root.tab = row.id
    else if (row.kind === "layout" && root.controlsEnabled && root.service) root.service.setLayout(row.id)
    else if (row.kind === "input" && root.controlsEnabled && root.service) root.service.setInput(row.id)
    else if (row.kind === "pane" && root.controlsEnabled && root.service) root.service.setPaneInput(row.pane, row.id)
    else if (row.kind === "audio" && root.controlsEnabled && root.service) root.service.setAudio(row.id)
    else if (row.kind === "lightPower" && root.controlsEnabled && !root.lighting.coresync && root.service)
      root.service.setLightPower(row.id)
    else if (row.kind === "effect" && root.lightingWritable && root.service)
      root.service.setLightEffect(row.id)
    else if (row.kind === "swatch" && root.colorControlsEnabled && root.service)
      root.service.setLightColor(row.id)
  }

  function applyBus() {
    if (!root.service) return
    var text = String(root.busDraft || "").trim()
    var n = 0
    if (text !== "") {
      n = parseInt(text, 10)
      if (!isFinite(n) || n < 0) return
    }
    if (typeof root.service.persistBus === "function") root.service.persistBus(n)
    else {
      root.service.bus = n
      root.service.diagnose()
      root.service.refresh()
    }
  }

  function nudgeColor(delta) {
    if (!root.colorControlsEnabled) return
    var current = root.colorSliderValue
    var next = Math.max(0, Math.min(51, current + delta))
    if (root.service) root.service.setLightColor(String(next))
  }

  PanelHero {
    Layout.fillWidth: true
    foreground: root.ink
    fontFamily: root.fontFamily
    title: "Odyssey G95NC"
    meta: {
      if (!root.service) return "Starting…"
      var bits = [String(root.layout.label || "Unknown")]
      if (root.service.pendingAction) bits.push(root.service.pendingAction)
      else if (root.service.mutating) bits.push("Working…")
      if (root.twoWayUnknown()) bits.push("2-way split")
      return bits.join(" · ")
    }
    iconComponent: Component {
      Text {
        text: root.service ? root.service.barGlyph : "󰍹"
        color: root.ink
        font.family: root.fontFamily
        font.pixelSize: Style.font.display
      }
    }
  }

  Repeater {
    model: root.issues
    BorderSurface {
      required property var modelData
      Layout.fillWidth: true
      implicitHeight: issueRow.implicitHeight + Style.space(16)
      color: Util.alpha(Commons.Color.urgent, 0.10)
      borderSpec: Border.flat(Commons.Color.urgent, 1)
      radius: Style.cornerRadius
      RowLayout {
        id: issueRow
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.margins: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(8)
        Text {
          Layout.fillWidth: true
          wrapMode: Text.WordWrap
          textFormat: Text.PlainText
          text: modelData.message
          color: root.ink
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
        }
        Button {
          visible: !!modelData.dismiss
          text: "Dismiss"
          bordered: true
          foreground: root.ink
          fontFamily: root.fontFamily
          hasCursor: root.cursorHere("dismiss", "dismiss")
          onClicked: if (root.service) root.service.dismissWriteError()
          onHovered: function(isHovered) { if (isHovered) root.pointCursor("dismiss", "dismiss") }
          Component.onCompleted: root.rememberCursor("dismiss", "dismiss", this)
        }
      }
    }
  }

  ColumnLayout {
    visible: root.issues.length > 0
    Layout.fillWidth: true
    spacing: Style.space(6)
    Text {
      Layout.fillWidth: true
      wrapMode: Text.WordWrap
      textFormat: Text.PlainText
      text: "If auto-detect misses the panel, enter the I2C bus number from the display list. Enter 0 to return to auto-detect."
      color: root.ink
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
    RowLayout {
      Layout.fillWidth: true
      spacing: Style.space(8)
      TextField {
        id: busField
        Layout.fillWidth: true
        foreground: root.ink
        font.family: root.fontFamily
        placeholderText: "Bus number or 0 for auto"
        text: root.busDraft
        onTextEdited: root.busDraft = text
      }
      Button {
        text: "Use bus"
        bordered: true
        foreground: root.ink
        fontFamily: root.fontFamily
        hasCursor: root.cursorHere("bus", "bus")
        onClicked: root.applyBus()
        onHovered: function(isHovered) { if (isHovered) root.pointCursor("bus", "bus") }
        Component.onCompleted: root.rememberCursor("bus", "bus", this)
      }
    }
  }

  Row {
    Layout.fillWidth: true
    spacing: Style.spacing.xs
    Repeater {
      model: [
        { value: "layouts", label: "Layouts & Inputs" },
        { value: "lighting", label: "Core Lighting" }
      ]
      Button {
        required property var modelData
        width: (root.width - Style.spacing.xs) / 2
        text: modelData.label
        fontSize: Style.font.bodySmall
        bordered: true
        active: root.tab === modelData.value
        selected: root.tab === modelData.value
        hasCursor: root.cursorHere("tab", modelData.value)
        foreground: root.ink
        fontFamily: root.fontFamily
        onClicked: root.tab = modelData.value
        onHovered: function(isHovered) {
          if (!isHovered) return
          root.pointCursor("tab", modelData.value)
        }
        Component.onCompleted: root.rememberCursor("tab", modelData.value, this)
      }
    }
  }

  ColumnLayout {
    visible: root.tab === "layouts"
    Layout.fillWidth: true
    spacing: Style.space(10)

    PanelSectionHeader {
      text: "LAYOUT"
      foreground: root.ink
      color: root.ink
      fontFamily: root.fontFamily
    }

    GridLayout {
      Layout.fillWidth: true
      columns: 2
      columnSpacing: Style.space(8)
      rowSpacing: Style.space(8)
      Repeater {
        model: root.layoutButtons
        Item {
          required property var modelData
          Layout.fillWidth: true
          implicitHeight: layoutBtn.implicitHeight
          Button {
            id: layoutBtn
            anchors.fill: parent
            text: modelData.label
            bordered: true
            active: root.isActiveLayout(modelData.id)
            selected: root.isActiveLayout(modelData.id)
            hasCursor: root.cursorHere("layout", modelData.id)
            foreground: root.ink
            fontFamily: root.fontFamily
            enabled: root.controlsEnabled
            onClicked: if (root.service) root.service.setLayout(modelData.id)
            onHovered: function(isHovered) { if (isHovered) root.pointCursor("layout", modelData.id) }
            Component.onCompleted: root.rememberCursor("layout", modelData.id, this)
          }
          Rectangle {
            anchors.fill: parent
            visible: !root.controlsEnabled
            color: "transparent"
            border.width: 1
            border.color: root.ink
            radius: Style.cornerRadius
          }
        }
      }
    }

    PanelSectionHeader {
      visible: root.layout.family === "single" || root.layout.family === "unknown"
      text: "INPUT"
      foreground: root.ink
      color: root.ink
      fontFamily: root.fontFamily
    }
    Flow {
      visible: root.layout.family === "single" || root.layout.family === "unknown"
      Layout.fillWidth: true
      spacing: Style.space(6)
      Repeater {
        model: root.inputButtons
        Item {
          required property var modelData
          implicitWidth: inputBtn.implicitWidth
          implicitHeight: inputBtn.implicitHeight
          Button {
            id: inputBtn
            text: modelData.label
            bordered: true
            active: root.singleInputActive(modelData.raw)
            selected: root.singleInputActive(modelData.raw)
            hasCursor: root.cursorHere("input", modelData.id)
            foreground: root.ink
            fontFamily: root.fontFamily
            enabled: root.controlsEnabled
            onClicked: if (root.service) root.service.setInput(modelData.id)
            onHovered: function(isHovered) { if (isHovered) root.pointCursor("input", modelData.id) }
            Component.onCompleted: root.rememberCursor("input", modelData.id, this)
          }
          Rectangle {
            anchors.fill: parent
            visible: !root.controlsEnabled
            color: "transparent"
            border.width: 1
            border.color: root.ink
            radius: Style.cornerRadius
          }
        }
      }
    }

    Repeater {
      model: root.layout.panes || []
      ColumnLayout {
        id: paneCol
        required property string modelData
        readonly property string paneId: modelData
        Layout.fillWidth: true
        spacing: Style.space(6)
        PanelSectionHeader {
          text: root.paneTitle(paneCol.paneId) + "  ·  " + root.paneSourceLabel(paneCol.paneId)
          foreground: root.ink
          color: root.ink
          fontFamily: root.fontFamily
        }
        Flow {
          Layout.fillWidth: true
          spacing: Style.space(6)
          Repeater {
            model: root.paneInputButtons
            Item {
              required property var modelData
              implicitWidth: paneBtn.implicitWidth
              implicitHeight: paneBtn.implicitHeight
              Button {
                id: paneBtn
                text: modelData.label
                bordered: true
                active: root.sourceActive(paneCol.paneId, modelData.raw)
                selected: root.sourceActive(paneCol.paneId, modelData.raw)
                hasCursor: root.cursorHere("pane", modelData.id, paneCol.paneId)
                foreground: root.ink
                fontFamily: root.fontFamily
                enabled: root.controlsEnabled
                onClicked: if (root.service) root.service.setPaneInput(paneCol.paneId, modelData.id)
                onHovered: function(isHovered) { if (isHovered) root.pointCursor("pane", modelData.id, paneCol.paneId) }
                Component.onCompleted: root.rememberCursor("pane", modelData.id, this, paneCol.paneId)
              }
              Rectangle {
                anchors.fill: parent
                visible: !root.controlsEnabled
                color: "transparent"
                border.width: 1
                border.color: root.ink
                radius: Style.cornerRadius
              }
            }
          }
        }
      }
    }

    PanelSectionHeader {
      visible: root.layout.family !== "single"
      text: "PBP AUDIO"
      foreground: root.ink
      color: root.ink
      fontFamily: root.fontFamily
    }
    Flow {
      visible: root.layout.family !== "single"
      Layout.fillWidth: true
      spacing: Style.space(6)
      Repeater {
        model: root.layout.family === "3pbp"
          ? [{ id: "0", label: "Left" }, { id: "1", label: "Middle" }, { id: "2", label: "Right" }]
          : (root.layout.family === "pip"
            ? [{ id: "0", label: "Main" }, { id: "2", label: "PIP window" }]
            : [{ id: "0", label: "Left" }, { id: "2", label: "Right" }])
        Item {
          required property var modelData
          implicitWidth: audioBtn.implicitWidth
          implicitHeight: audioBtn.implicitHeight
          Button {
            id: audioBtn
            text: modelData.label
            bordered: true
            active: root.status && root.status.audio && String(root.status.audio.pane) === modelData.id
            selected: root.status && root.status.audio && String(root.status.audio.pane) === modelData.id
            hasCursor: root.cursorHere("audio", modelData.id)
            foreground: root.ink
            fontFamily: root.fontFamily
            enabled: root.controlsEnabled
            onClicked: if (root.service) root.service.setAudio(modelData.id)
            onHovered: function(isHovered) { if (isHovered) root.pointCursor("audio", modelData.id) }
            Component.onCompleted: root.rememberCursor("audio", modelData.id, this)
          }
          Rectangle {
            anchors.fill: parent
            visible: !root.controlsEnabled
            color: "transparent"
            border.width: 1
            border.color: root.ink
            radius: Style.cornerRadius
          }
        }
      }
    }
  }

  ColumnLayout {
    visible: root.tab === "lighting"
    Layout.fillWidth: true
    spacing: Style.space(10)

    PanelSectionHeader {
      text: "POWER"
      foreground: root.ink
      color: root.ink
      fontFamily: root.fontFamily
    }
    RowLayout {
      Layout.fillWidth: true
      spacing: Style.space(8)
      Item {
        Layout.fillWidth: true
        implicitHeight: lightOff.implicitHeight
        Button {
          id: lightOff
          anchors.fill: parent
          text: "Off"
          bordered: true
          active: root.lighting.power === 0
          selected: root.lighting.power === 0
          hasCursor: root.cursorHere("lightPower", "off")
          foreground: root.ink
          fontFamily: root.fontFamily
          enabled: root.controlsEnabled && !root.lighting.coresync
          onClicked: if (root.service) root.service.setLightPower("off")
          onHovered: function(isHovered) { if (isHovered) root.pointCursor("lightPower", "off") }
          Component.onCompleted: root.rememberCursor("lightPower", "off", this)
        }
        Rectangle {
          anchors.fill: parent
          visible: !(root.controlsEnabled && !root.lighting.coresync)
          color: "transparent"
          border.width: 1
          border.color: root.ink
          radius: Style.cornerRadius
        }
      }
      Item {
        Layout.fillWidth: true
        implicitHeight: lightManual.implicitHeight
        Button {
          id: lightManual
          anchors.fill: parent
          text: "Manual"
          bordered: true
          active: root.lighting.power === 1
          selected: root.lighting.power === 1
          hasCursor: root.cursorHere("lightPower", "manual")
          foreground: root.ink
          fontFamily: root.fontFamily
          enabled: root.controlsEnabled && !root.lighting.coresync
          onClicked: if (root.service) root.service.setLightPower("manual")
          onHovered: function(isHovered) { if (isHovered) root.pointCursor("lightPower", "manual") }
          Component.onCompleted: root.rememberCursor("lightPower", "manual", this)
        }
        Rectangle {
          anchors.fill: parent
          visible: !(root.controlsEnabled && !root.lighting.coresync)
          color: "transparent"
          border.width: 1
          border.color: root.ink
          radius: Style.cornerRadius
        }
      }
    }
    Text {
      visible: !!root.lighting.coresync
      Layout.fillWidth: true
      wrapMode: Text.WordWrap
      textFormat: Text.PlainText
      text: "CoreSync is on. Turn it off in the monitor menu (Game → Core Lighting) before lighting can be changed here."
      color: root.ink
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
    }

    PanelSectionHeader {
      text: root.lighting.power === 1 ? "EFFECT" : "EFFECT  ·  n/a"
      foreground: root.ink
      color: root.ink
      fontFamily: root.fontFamily
    }
    GridLayout {
      Layout.fillWidth: true
      columns: 2
      columnSpacing: Style.space(8)
      rowSpacing: Style.space(8)
      Repeater {
        model: [
          { id: 0, label: "Aurora" },
          { id: 1, label: "Aurora Rotation" },
          { id: 2, label: "Comet" },
          { id: 3, label: "Static" },
          { id: 4, label: "Rainbow" },
          { id: 5, label: "Breathing" }
        ]
        Item {
          required property var modelData
          Layout.fillWidth: true
          implicitHeight: effectBtn.implicitHeight
          Button {
            id: effectBtn
            anchors.fill: parent
            text: modelData.label
            bordered: true
            active: root.lighting.effect === modelData.id
            selected: root.lighting.effect === modelData.id
            hasCursor: root.cursorHere("effect", String(modelData.id))
            foreground: root.ink
            fontFamily: root.fontFamily
            enabled: root.lightingWritable
            onClicked: if (root.service) root.service.setLightEffect(String(modelData.id))
            onHovered: function(isHovered) { if (isHovered) root.pointCursor("effect", String(modelData.id)) }
            Component.onCompleted: root.rememberCursor("effect", String(modelData.id), this)
          }
          Rectangle {
            anchors.fill: parent
            visible: !root.lightingWritable
            color: "transparent"
            border.width: 1
            border.color: root.ink
            radius: Style.cornerRadius
          }
        }
      }
    }

    PanelSectionHeader {
      text: root.colorHeader()
      foreground: root.ink
      color: root.ink
      fontFamily: root.fontFamily
    }
    Flow {
      Layout.fillWidth: true
      spacing: Style.space(6)
      Repeater {
        model: root.colorSwatches
        Rectangle {
          required property var modelData
          required property int index
          width: Style.space(22)
          height: Style.space(22)
          radius: Style.space(4)
          color: modelData.color
          border.width: ((root.colorApplicable && root.lighting.color === modelData.id) || root.cursorHere("swatch", String(modelData.id))) ? 2 : 1
          border.color: (root.colorApplicable && root.lighting.color === modelData.id) ? Commons.Color.accent : root.ink
          Rectangle {
            anchors.fill: parent
            anchors.margins: -2
            visible: modelData.color === "#202020" || !root.colorControlsEnabled
            color: "transparent"
            border.width: 1
            border.color: root.ink
            radius: parent.radius
          }
          MouseArea {
            anchors.fill: parent
            enabled: root.colorControlsEnabled
            cursorShape: Qt.PointingHandCursor
            onClicked: if (root.service) root.service.setLightColor(String(parent.modelData.id))
            onContainsMouseChanged: if (containsMouse) root.pointCursor("swatch", String(parent.modelData.id))
          }
          Component.onCompleted: root.rememberCursor("swatch", String(modelData.id), this)
        }
      }
    }
    RowLayout {
      Layout.fillWidth: true
      spacing: Style.space(8)
      Item {
        implicitWidth: colorMinus.implicitWidth
        implicitHeight: colorMinus.implicitHeight
        Button {
          id: colorMinus
          text: "−"
          bordered: true
          foreground: root.ink
          fontFamily: root.fontFamily
          enabled: root.colorControlsEnabled
          hasCursor: root.cursorHere("slider", "color")
          onClicked: root.nudgeColor(-1)
          onHovered: function(isHovered) { if (isHovered) root.pointCursor("slider", "color") }
          Component.onCompleted: root.rememberCursor("slider", "color", this)
        }
        Rectangle {
          anchors.fill: parent
          visible: !root.colorControlsEnabled
          color: "transparent"
          border.width: 1
          border.color: root.ink
          radius: Style.cornerRadius
        }
      }
      PanelSlider {
        Layout.fillWidth: true
        bar: root.bar
        minimum: 0
        maximum: 51
        step: 1
        integer: true
        value: root.colorSliderValue
        enabled: root.colorControlsEnabled
        onReleased: function(v) {
          if (root.colorControlsEnabled && root.service) root.service.setLightColor(String(Math.round(v)))
        }
      }
      Item {
        implicitWidth: colorPlus.implicitWidth
        implicitHeight: colorPlus.implicitHeight
        Button {
          id: colorPlus
          text: "+"
          bordered: true
          foreground: root.ink
          fontFamily: root.fontFamily
          enabled: root.colorControlsEnabled
          onClicked: root.nudgeColor(1)
          onHovered: function(isHovered) { if (isHovered) root.pointCursor("slider", "color") }
        }
        Rectangle {
          anchors.fill: parent
          visible: !root.colorControlsEnabled
          color: "transparent"
          border.width: 1
          border.color: root.ink
          radius: Style.cornerRadius
        }
      }
    }
    Text {
      visible: root.colorHintVisible
      Layout.fillWidth: true
      wrapMode: Text.WordWrap
      textFormat: Text.PlainText
      text: root.lighting.power === 1
        ? "Lighting color is n/a for this effect. Comet, Static, and Breathing use a single color."
        : "Lighting color is n/a until Core Lighting is set to Manual."
      color: root.ink
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
  }
}
