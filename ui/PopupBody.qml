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
  readonly property bool typing: busField.activeFocus

  readonly property color ink: bar ? bar.foreground : Commons.Color.foreground
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property var status: service ? service.status : null
  readonly property var layout: status && status.layout ? status.layout : ({ family: "unknown", panes: [], label: "Unknown" })
  readonly property var lighting: status && status.lighting ? status.lighting : ({})
  readonly property var issues: {
    var list = []
    if (service && service.diagnostics && service.diagnostics.issues)
      list = service.diagnostics.issues
    if (service && service.lastError)
      list = list.concat([{ code: "error", message: service.lastError }])
    return list
  }

  signal closeRequested()

  spacing: Style.space(12)

  PanelHero {
    Layout.fillWidth: true
    foreground: root.ink
    fontFamily: root.fontFamily
    title: "Odyssey G95NC"
    meta: {
      if (!root.service) return "STARTING…"
      if (root.service.busy) return "WORKING…"
      var bits = [String(root.layout.label || "UNKNOWN").toUpperCase()]
      if (root.status && root.status.bus) bits.push("BUS " + root.status.bus)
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
      implicitHeight: issueText.implicitHeight + Style.space(16)
      color: Util.alpha(Commons.Color.urgent, 0.10)
      borderSpec: Border.flat(Commons.Color.urgent, 1)
      radius: Style.cornerRadius
      Text {
        id: issueText
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.margins: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        wrapMode: Text.WordWrap
        textFormat: Text.PlainText
        text: modelData.message
        color: root.ink
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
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
      text: "If auto-detect misses the panel, enter the I2C bus from `ddcutil detect`."
      color: Qt.darker(root.ink, 1.4)
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
    }
    RowLayout {
      Layout.fillWidth: true
      spacing: Style.space(8)
      TextField {
        id: busField
        Layout.fillWidth: true
        foreground: root.ink
        font.family: root.fontFamily
        placeholderText: "Bus number"
        text: root.busDraft
        onTextEdited: root.busDraft = text
      }
      Button {
        text: "Use bus"
        bordered: true
        foreground: root.ink
        fontFamily: root.fontFamily
        onClicked: {
          var n = parseInt(root.busDraft, 10)
          if (root.service && n > 0) {
            root.service.bus = n
            root.service.diagnose()
            root.service.refresh()
          }
        }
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
        fontSize: Style.font.caption
        bordered: true
        active: root.tab === modelData.value
        foreground: root.ink
        fontFamily: root.fontFamily
        onClicked: root.tab = modelData.value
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
      fontFamily: root.fontFamily
    }

    GridLayout {
      Layout.fillWidth: true
      columns: 2
      columnSpacing: Style.space(8)
      rowSpacing: Style.space(8)
      Repeater {
        model: [
          { id: "single", label: "Single" },
          { id: "pbp", label: "2-way last" },
          { id: "5050", label: "2-way 50/50" },
          { id: "219", label: "2-way 21:9" },
          { id: "uneven", label: "2-way uneven" },
          { id: "pip", label: "PIP" },
          { id: "3pbp-square", label: "3PBP square" },
          { id: "3pbp-502525", label: "3PBP 50/25/25" },
          { id: "3pbp-255025", label: "3PBP 25/50/25" },
          { id: "3pbp-252550", label: "3PBP 25/25/50" }
        ]
        Button {
          required property var modelData
          Layout.fillWidth: true
          text: modelData.label
          bordered: true
          active: root.isActiveLayout(modelData.id)
          foreground: root.ink
          fontFamily: root.fontFamily
          enabled: root.service && !root.service.busy
          onClicked: if (root.service) root.service.setLayout(modelData.id)
        }
      }
    }

    PanelSectionHeader {
      visible: root.layout.family === "single" || root.layout.family === "unknown"
      text: "INPUT"
      foreground: root.ink
      fontFamily: root.fontFamily
    }
    Flow {
      visible: root.layout.family === "single" || root.layout.family === "unknown"
      Layout.fillWidth: true
      spacing: Style.space(6)
      Repeater {
        model: [
          { id: "dp", label: "DisplayPort" },
          { id: "hdmi1", label: "HDMI 1" },
          { id: "hdmi2", label: "HDMI 2" },
          { id: "hdmi3", label: "HDMI 3" }
        ]
        Button {
          required property var modelData
          text: modelData.label
          bordered: true
          foreground: root.ink
          fontFamily: root.fontFamily
          enabled: root.service && !root.service.busy
          onClicked: if (root.service) root.service.setInput(modelData.id)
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
          text: (paneCol.paneId === "left" ? "LEFT / MAIN" : paneCol.paneId === "middle" ? "MIDDLE" : "RIGHT") + " INPUT"
          foreground: root.ink
          fontFamily: root.fontFamily
        }
        Flow {
          Layout.fillWidth: true
          spacing: Style.space(6)
          Repeater {
            model: [
              { id: "dp", label: "DP" },
              { id: "hdmi1", label: "HDMI 1" },
              { id: "hdmi2", label: "HDMI 2" },
              { id: "hdmi3", label: "HDMI 3" }
            ]
            Button {
              required property var modelData
              text: modelData.label
              bordered: true
              foreground: root.ink
              fontFamily: root.fontFamily
              enabled: root.service && !root.service.busy
              onClicked: if (root.service) root.service.setPaneInput(paneCol.paneId, modelData.id)
            }
          }
        }
      }
    }

    PanelSectionHeader {
      visible: root.layout.family !== "single"
      text: "PBP AUDIO"
      foreground: root.ink
      fontFamily: root.fontFamily
    }
    Flow {
      visible: root.layout.family !== "single"
      Layout.fillWidth: true
      spacing: Style.space(6)
      Repeater {
        model: root.layout.family === "3pbp"
          ? [{ id: "0", label: "Left" }, { id: "1", label: "Middle" }, { id: "2", label: "Right" }]
          : [{ id: "0", label: "Left" }, { id: "2", label: "Right" }]
        Button {
          required property var modelData
          text: modelData.label
          bordered: true
          active: root.status && root.status.audio && String(root.status.audio.pane) === modelData.id
          foreground: root.ink
          fontFamily: root.fontFamily
          enabled: root.service && !root.service.busy
          onClicked: if (root.service) root.service.setAudio(modelData.id)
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
      fontFamily: root.fontFamily
    }
    RowLayout {
      Layout.fillWidth: true
      spacing: Style.space(8)
      Button {
        Layout.fillWidth: true
        text: "Off"
        bordered: true
        active: root.lighting.power === 0
        foreground: root.ink
        fontFamily: root.fontFamily
        enabled: root.service && !root.service.busy && !root.lighting.coresync
        onClicked: if (root.service) root.service.setLightPower("off")
      }
      Button {
        Layout.fillWidth: true
        text: "Manual"
        bordered: true
        active: root.lighting.power === 1
        foreground: root.ink
        fontFamily: root.fontFamily
        enabled: root.service && !root.service.busy && !root.lighting.coresync
        onClicked: if (root.service) root.service.setLightPower("manual")
      }
    }
    Text {
      visible: !!root.lighting.coresync
      Layout.fillWidth: true
      wrapMode: Text.WordWrap
      textFormat: Text.PlainText
      text: "CoreSync is on. Turn it off in the monitor OSD (Game → Core Lighting) before DDC can change lighting."
      color: Qt.darker(root.ink, 1.3)
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
    }

    PanelSectionHeader {
      text: "EFFECT"
      foreground: root.ink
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
        Button {
          required property var modelData
          Layout.fillWidth: true
          text: modelData.label
          bordered: true
          active: root.lighting.effect === modelData.id
          foreground: root.ink
          fontFamily: root.fontFamily
          enabled: root.service && !root.service.busy && root.lighting.power === 1
          onClicked: if (root.service) root.service.setLightEffect(String(modelData.id))
        }
      }
    }

    PanelSectionHeader {
      text: "COLOR  " + (root.lighting.color !== null && root.lighting.color !== undefined ? root.lighting.color : "—")
      foreground: root.ink
      fontFamily: root.fontFamily
    }
    Flow {
      Layout.fillWidth: true
      spacing: Style.space(6)
      Repeater {
        model: [
          { id: 0, color: "#ff2a2a" },
          { id: 4, color: "#ff8a1a" },
          { id: 8, color: "#f5e14a" },
          { id: 13, color: "#3dcc5a" },
          { id: 18, color: "#2aa8ff" },
          { id: 24, color: "#e056c8" },
          { id: 30, color: "#ffffff" },
          { id: 39, color: "#7a1a1a" },
          { id: 51, color: "#202020" }
        ]
        Rectangle {
          required property var modelData
          width: Style.space(22)
          height: Style.space(22)
          radius: Style.space(4)
          color: modelData.color
          border.width: root.lighting.color === modelData.id ? 2 : 1
          border.color: root.lighting.color === modelData.id ? Commons.Color.accent : Util.alpha(root.ink, 0.35)
          opacity: root.lighting.colorApplicable ? 1 : 0.4
          MouseArea {
            anchors.fill: parent
            enabled: root.service && !root.service.busy && root.lighting.power === 1
            cursorShape: Qt.PointingHandCursor
            onClicked: if (root.service) root.service.setLightColor(String(parent.modelData.id))
          }
        }
      }
    }
    RowLayout {
      Layout.fillWidth: true
      spacing: Style.space(8)
      Button {
        text: "−"
        bordered: true
        foreground: root.ink
        fontFamily: root.fontFamily
        enabled: root.service && !root.service.busy && root.lighting.power === 1
        onClicked: root.nudgeColor(-1)
      }
      Item {
        Layout.fillWidth: true
        implicitHeight: Style.space(18)
        Rectangle {
          anchors.verticalCenter: parent.verticalCenter
          width: parent.width
          height: Style.space(6)
          radius: height / 2
          color: Util.alpha(root.ink, 0.15)
          Rectangle {
            width: parent.width * Math.max(0, Math.min(51, Number(root.lighting.color || 0))) / 51
            height: parent.height
            radius: parent.radius
            color: Commons.Color.accent
          }
        }
        MouseArea {
          anchors.fill: parent
          enabled: root.service && !root.service.busy && root.lighting.power === 1
          onClicked: function(mouse) {
            var v = Math.round((mouse.x / width) * 51)
            if (root.service) root.service.setLightColor(String(Math.max(0, Math.min(51, v))))
          }
        }
      }
      Button {
        text: "+"
        bordered: true
        foreground: root.ink
        fontFamily: root.fontFamily
        enabled: root.service && !root.service.busy && root.lighting.power === 1
        onClicked: root.nudgeColor(1)
      }
    }
  }

  function isActiveLayout(id) {
    var cmd = root.layout.command
    var map = {
      single: 0x00, pbp: 0x01, "5050": 0x03, "219": 0x04, uneven: 0x05,
      pip: 0x10, "3pbp-square": 0x06, "3pbp-502525": 0x07, "3pbp-255025": 0x08, "3pbp-252550": 0x09
    }
    // getvcp E2 returns status 0x3901 for every 2-way split, so highlight
    // the 2-way family button when the exact ratio is not readable.
    if (id === "pbp" && root.layout.family === "2pbp" && (cmd === 0x01 || cmd === 0x03 || cmd === 0x04 || cmd === 0x05))
      return true
    return map[id] === cmd
  }

  function nudgeColor(delta) {
    var current = Number(root.lighting.color || 0)
    var next = Math.max(0, Math.min(51, current + delta))
    if (root.service) root.service.setLightColor(String(next))
  }

  onOpenedChanged: {
    if (opened && service) service.refresh()
  }
}
