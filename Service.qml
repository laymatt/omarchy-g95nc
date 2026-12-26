import QtQuick
import Quickshell
import Quickshell.Io

// One G95NC controller for the whole shell. Bar widgets only render this
// state and call these functions. Every ddcutil / g95nc-ctl invocation runs
// asynchronously through Quickshell Process so the bar never blocks.
Item {
  id: root
  width: 0
  height: 0
  visible: false

  property var shell: null
  property var manifest: null

  readonly property string pluginId: "laymatt.g95nc"
  readonly property string pluginDir: decodeURIComponent(String(Qt.resolvedUrl(".")).replace(/^file:\/\//, "")).replace(/\/$/, "")
  readonly property string ctl: pluginDir + "/bin/g95nc-ctl"

  property int bus: 0
  property int pollSeconds: 12

  property bool busy: false
  property bool ready: false
  property string lastError: ""
  property string writeError: ""
  property string pendingAction: ""
  property string lastTwoWay: ""
  property var status: null
  property var lastPaneSources: ({})
  property var diagnostics: null
  property string layoutFamily: "unknown"
  property string layoutLabel: "G95NC"
  property string barGlyph: "󰍹"

  property var queue: []
  property var current: null
  property bool jobStarted: false
  property bool finishing: false

  function applySettings(s) {
    function get(k, d) { return s && s[k] !== undefined && s[k] !== null ? s[k] : d }
    var configured = Math.max(0, Number(get("bus", 0)) || 0)
    // Widget setting 0 means auto-detect. Keep a popover-persisted bus unless
    // the user explicitly set a non-zero override in plugin settings.
    if (configured > 0) bus = configured
    pollSeconds = Math.max(4, Math.min(60, Number(get("pollSeconds", 12)) || 12))
    poll.interval = pollSeconds * 1000
  }

  function persistBus(n) {
    bus = Math.max(0, Number(n) || 0)
    enqueue(["config", "--set-bus", String(bus), "--json"], function(code, out) {
      if (code !== 0) {
        try {
          var parsed = JSON.parse(out)
          root.writeError = String(parsed.error || "Could not save the bus override")
        } catch (e) {
          root.writeError = "Could not save the bus override"
        }
      }
      root.refresh()
    })
  }

  function ctlArgs(extra) {
    var args = [root.ctl]
    if (root.bus > 0) {
      args.push("--bus")
      args.push(String(root.bus))
    }
    return args.concat(extra)
  }

  function enqueue(extra, onDone) {
    queue = queue.concat([{ args: extra, done: onDone || null }])
    pump()
  }

  function pump() {
    if (current || queue.length === 0) return
    if (runner.running) return
    current = queue[0]
    queue = queue.slice(1)
    busy = true
    jobStarted = false
    finishing = false
    runner.command = root.ctlArgs(current.args)
    runner.running = true
    watchdog.interval = root.watchdogMs(current.args)
    watchdog.restart()
    startWatch.restart()
  }

  function watchdogMs(args) {
    var cmd = args && args.length ? String(args[0]) : ""
    if (cmd === "layout" || cmd === "pane-input" || cmd === "input") return 35000
    if (cmd === "status" || cmd === "detect" || cmd === "diagnose" || cmd === "config") return 30000
    return 32000
  }

  function finishJob(code, out, err) {
    if (!root.current || root.finishing) return
    root.finishing = true
    watchdog.stop()
    startWatch.stop()
    var job = root.current
    root.current = null
    root.busy = false
    root.jobStarted = false
    if (job && job.done) job.done(code, String(out || ""), String(err || ""))
    if (!job || !job.done) root.pendingAction = ""
    root.pump()
  }

  function refresh() {
    enqueue(["status", "--json"], function(code, out) {
      applyStatus(code, out)
    })
  }

  function diagnose() {
    enqueue(["diagnose", "--json"], function(code, out) {
      try {
        root.diagnostics = JSON.parse(out)
      } catch (e) {
        root.diagnostics = { ok: false, issues: [{ code: "parse", message: out || "diagnose failed" }] }
      }
      if (code !== 0 && root.diagnostics && root.diagnostics.issues && root.diagnostics.issues.length)
        root.lastError = root.diagnostics.issues[0].message
    })
  }

  function applyStatus(code, out) {
    try {
      var parsed = JSON.parse(out)
      if (parsed.ok === false && parsed.error) {
        root.lastError = String(parsed.error)
        root.ready = false
      } else {
        root.lastError = ""
        root.ready = true
      }
      var layout = parsed.layout || {}
      root.layoutFamily = String(layout.family || "unknown")
      root.layoutLabel = String(layout.label || "G95NC")
      root.barGlyph = glyphFor(root.layoutFamily)
      if (parsed.diagnostics) root.diagnostics = parsed.diagnostics
      parsed.paneSources = root.mergePaneSources(parsed.paneSources)
      if (parsed.lighting)
        parsed.lighting = root.normalizeLighting(parsed.lighting)
      root.status = parsed
      if (parsed.lastTwoWay) root.lastTwoWay = String(parsed.lastTwoWay)
      if (layout.command === 0x03) root.lastTwoWay = "5050"
      else if (layout.command === 0x04) root.lastTwoWay = "219"
      else if (layout.command === 0x05) root.lastTwoWay = "uneven"
      root.pendingAction = ""
    } catch (e) {
      root.lastError = out ? String(out).trim() : "Could not read G95NC status"
      root.ready = false
      root.pendingAction = ""
    }
  }

  function normalizeLighting(lighting) {
    var next = ({})
    var src = lighting || ({})
    for (var key in src)
      next[key] = src[key]
    var power = next.power === null || next.power === undefined ? null : Number(next.power)
    var effect = next.effect === null || next.effect === undefined ? null : Number(next.effect)
    var rawColor = next.color
    var colorNum = (rawColor === null || rawColor === undefined || rawColor === "") ? NaN : Number(rawColor)
    // 0xFA returns 0xFD (253) while a multi-color effect such as Aurora is
    // active. Any value outside 0–51 is treated as n/a so the popover never
    // binds a bogus swatch or slider index.
    var colorInRange = isFinite(colorNum) && colorNum >= 0 && colorNum <= 51 && colorNum !== 0xFD
    var capableEffect = effect === 2 || effect === 3 || effect === 5
    var applicable = power === 1 && capableEffect && colorInRange && next.colorApplicable !== false
    next.colorApplicable = applicable
    next.color = applicable ? colorNum : null
    return next
  }

  function mergePaneSources(panes) {
    var merged = panes || ({ left: null, middle: null, right: null, labels: ({}) })
    var stored = root.lastPaneSources || ({})
    var labels = { 0x00: "HDMI 1", 0x01: "HDMI 2", 0x02: "HDMI 3", 0x10: "DisplayPort" }
    var nextLabels = merged.labels || ({})
    var panesOut = {
      raw: merged.raw,
      left: merged.left,
      middle: merged.middle,
      right: merged.right,
      labels: nextLabels
    }
    var names = ["left", "middle", "right"]
    for (var i = 0; i < names.length; i++) {
      var pane = names[i]
      if ((panesOut[pane] === null || panesOut[pane] === undefined) && stored[pane] !== undefined && stored[pane] !== null)
        panesOut[pane] = stored[pane]
    }
    panesOut.labels = ({})
    for (var j = 0; j < names.length; j++) {
      var key = names[j]
      if (panesOut[key] !== null && panesOut[key] !== undefined && labels[panesOut[key]])
        panesOut.labels[key] = labels[panesOut[key]]
    }
    return panesOut
  }

  function rememberPaneSource(pane, source) {
    var next = ({})
    var current = root.lastPaneSources || ({})
    next.left = current.left
    next.middle = current.middle
    next.right = current.right
    next[String(pane)] = source
    root.lastPaneSources = next
  }

  function glyphFor(family) {
    if (family === "2pbp") return "󰹑"
    if (family === "3pbp") return "󰍺"
    if (family === "pip") return "󰹙"
    if (family === "single") return "󰍹"
    return "󰍹"
  }

  function actionLabel(args) {
    if (!args || args.length === 0) return "Working"
    if (args[0] === "layout") {
      var names = {
        single: "Single", pbp: "2-way (last used)", "5050": "2-way 50/50",
        "219": "2-way 21:9", uneven: "2-way uneven", pip: "PIP",
        "3pbp-square": "3PBP square", "3pbp-502525": "3PBP 50/25/25",
        "3pbp-255025": "3PBP 25/50/25", "3pbp-252550": "3PBP 25/25/50"
      }
      return "Switching to " + (names[args[1]] || args[1]) + "…"
    }
    if (args[0] === "pane-input") return "Switching " + args[1] + " input…"
    if (args[0] === "input") return "Switching input…"
    if (args[0] === "audio") return "Switching audio…"
    if (args[0] === "lighting") return "Updating lighting…"
    return "Working…"
  }

  function setLayout(name) {
    mutate(["layout", String(name), "--json"])
  }
  function setPaneInput(pane, source) {
    var raw = { dp: 0x10, hdmi1: 0x00, hdmi2: 0x01, hdmi3: 0x02 }[String(source)]
    mutate(["pane-input", String(pane), String(source), "--json"], function() {
      if (raw !== undefined) root.rememberPaneSource(pane, raw)
    })
  }
  function setInput(source) { mutate(["input", String(source), "--json"]) }
  function setAudio(pane) { mutate(["audio", String(pane), "--json"]) }
  function setLightPower(value) { mutate(["lighting", "power", String(value), "--json"]) }
  function setLightEffect(value) { mutate(["lighting", "effect", String(value), "--json"]) }
  function setLightColor(value) { mutate(["lighting", "color", String(value), "--json"]) }

  function dismissWriteError() { writeError = "" }

  function mutate(args, onSuccess) {
    if (busy && current && JSON.stringify(current.args) === JSON.stringify(args)) return
    pendingAction = actionLabel(args)
    enqueue(args, function(code, out, err) {
      if (code !== 0) {
        try {
          var parsed = JSON.parse(out)
          root.writeError = String(parsed.error || err || "Command failed")
        } catch (e) {
          root.writeError = String(err || out || "Command failed").trim()
        }
        root.pendingAction = ""
      } else {
        root.writeError = ""
        try {
          var okParsed = JSON.parse(out)
          if (okParsed.lastTwoWay) root.lastTwoWay = String(okParsed.lastTwoWay)
          if (okParsed.paneSources) {
            var src = okParsed.paneSources
            if (src.left !== null && src.left !== undefined) root.rememberPaneSource("left", src.left)
            if (src.middle !== null && src.middle !== undefined) root.rememberPaneSource("middle", src.middle)
            if (src.right !== null && src.right !== undefined) root.rememberPaneSource("right", src.right)
          }
        } catch (e2) {}
        if (onSuccess) onSuccess()
      }
      root.refresh()
    })
  }

  Process {
    id: runner
    stdout: StdioCollector { id: runnerOut; waitForEnd: true }
    stderr: StdioCollector { id: runnerErr; waitForEnd: true }
    onStarted: root.jobStarted = true
    onExited: function(code) {
      if (root.current)
        root.finishJob(code, String(runnerOut.text || ""), String(runnerErr.text || ""))
      else
        root.pump()
    }
    onRunningChanged: {
      if (running) {
        root.jobStarted = true
        return
      }
      // Quickshell never emits onExited if Process fails to spawn. Only treat
      // a drop to not-running as a start failure; successful/failed exits
      // still go through onExited so the real exit code is preserved.
      if (root.current && !root.finishing && !root.jobStarted)
        root.finishJob(-1, String(runnerOut.text || ""), String(runnerErr.text || "Could not start the G95NC helper"))
      else if (!root.current)
        root.pump()
    }
  }

  Timer {
    id: startWatch
    interval: 400
    repeat: false
    onTriggered: {
      if (root.current && !root.jobStarted && !runner.running)
        root.finishJob(-1, "", "Could not start the G95NC helper")
    }
  }

  Timer {
    id: watchdog
    interval: 32000
    repeat: false
    onTriggered: {
      if (!root.current) return
      if (runner.running) runner.running = false
      root.writeError = "The monitor took too long to respond. The last command was stopped."
      root.pendingAction = ""
      root.finishJob(-1, "", root.writeError)
    }
  }

  Timer {
    id: poll
    interval: root.pollSeconds * 1000
    repeat: true
    running: true
    triggeredOnStart: true
    onTriggered: if (!root.busy) root.refresh()
  }

  IpcHandler {
    target: "laymatt.g95nc"
    function status(): string { return JSON.stringify(root.status || {}) }
    function refresh(): string { root.refresh(); return "ok" }
    function layout(name: string): string { root.setLayout(name); return "ok" }
    function lighting(action: string, value: string): string {
      if (action === "power") root.setLightPower(value)
      else if (action === "effect") root.setLightEffect(value)
      else if (action === "color") root.setLightColor(value)
      return "ok"
    }
  }

  Component.onCompleted: {
    enqueue(["config", "--json"], function(code, out) {
      try {
        var parsed = JSON.parse(out)
        var cfg = parsed.config || {}
        if ((!root.bus || root.bus <= 0) && Number(cfg.bus) > 0) root.bus = Number(cfg.bus)
        if (cfg.lastTwoWay) root.lastTwoWay = String(cfg.lastTwoWay)
      } catch (e) {}
    })
    diagnose()
    refresh()
  }
}
