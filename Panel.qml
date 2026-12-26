import QtQuick
import QtQuick.Controls
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "ui"

// Bar icon and popover for the Odyssey G95NC. State lives in Service.qml.
Panel {
  id: root
  moduleName: "laymatt.g95nc"
  manageIpc: false

  readonly property string pluginId: "laymatt.g95nc"
  property var service: null

  function bindService() {
    if (service) return
    var host = bar && bar.shell ? bar.shell : null
    if (!host || typeof host.serviceFor !== "function") return
    var s = host.serviceFor(root.pluginId)
    if (!s) return
    service = s
    if (typeof service.applySettings === "function") service.applySettings(settings)
    if (typeof service.setPopoverOpen === "function") service.setPopoverOpen(root.opened)
  }

  onBarChanged: bindService()
  onSettingsChanged: if (service && typeof service.applySettings === "function") service.applySettings(settings)
  Component.onCompleted: bindService()

  Timer {
    interval: 500
    repeat: true
    running: root.service === null
    triggeredOnStart: true
    onTriggered: root.bindService()
  }

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property bool vertical: bar ? bar.vertical : false
  readonly property string labelMode: vertical ? "none" : String(setting("barLabel", "mode"))
  readonly property string glyph: service ? service.barGlyph : "󰍹"
  readonly property string modeLabel: {
    if (!service) return ""
    var family = service.layoutFamily
    if (family === "2pbp") return "2PBP"
    if (family === "3pbp") return "3PBP"
    if (family === "pip") return "PIP"
    if (family === "single") return "Single"
    return ""
  }
  readonly property string tooltip: {
    if (!service) return "G95NC: starting"
    if (service.writeError) return "G95NC: " + service.writeError
    if (service.lastError) return "G95NC: " + service.lastError
    return "G95NC · " + (service.layoutLabel || "Unknown")
  }

  implicitWidth: button.item ? button.item.implicitWidth : 0
  implicitHeight: button.item ? button.item.implicitHeight : 0

  Loader {
    id: button
    anchors.fill: parent
    sourceComponent: root.labelMode !== "none" && root.modeLabel !== "" ? labelledButton : iconButton
  }

  Component {
    id: iconButton
    BarIconButton {
      anchors.fill: parent
      bar: root.bar
      text: root.glyph
      tooltipText: root.tooltip
      active: root.opened
      onPressed: function(b) { root.toggle() }
    }
  }

  Component {
    id: labelledButton
    WidgetButton {
      anchors.fill: parent
      bar: root.bar
      text: root.glyph + "  " + root.modeLabel
      tooltipText: root.tooltip
      active: root.opened
      onPressed: function(b) { root.toggle() }
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keys
    contentWidth: panel.fittedContentWidth(Style.space(460))
    contentHeight: panel.fittedContentHeight(Math.min(body.implicitHeight, Style.space(820)), Style.space(820))

    PanelKeyCatcher {
      id: keys
      anchors.fill: parent
      blocked: body.typing
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onMoveRequested: function(dx, dy) {
        body.moveCursor(dx, dy)
        body.revealCursor()
      }
      onActivateRequested: if (body.cursorActive) body.activateCursor()
      onTextKey: function(text) {
        if (text === "1") body.tab = "layouts"
        else if (text === "2") body.tab = "lighting"
      }

      Flickable {
        id: flick
        anchors.fill: parent
        contentWidth: width
        contentHeight: body.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { policy: flick.interactive ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff }

        PopupBody {
          id: body
          width: flick.width
          bar: root.bar
          service: root.service
          opened: root.opened
          flickable: flick
        }
      }
    }
  }

  onOpenedChanged: {
    if (service && typeof service.setPopoverOpen === "function")
      service.setPopoverOpen(opened)
    if (opened && service) {
      body.cursorActive = false
      service.refresh()
    }
  }
}
