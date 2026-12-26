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
  property var status: null
  property var diagnostics: null
  property string layoutFamily: "unknown"
  property string layoutLabel: "G95NC"
  property string barGlyph: "󰍹"

  property var queue: []
  property var current: null

  function applySettings(s) {
    function get(k, d) { return s && s[k] !== undefined && s[k] !== null ? s[k] : d }
    bus = Math.max(0, Number(get("bus", 0)) || 0)
    pollSeconds = Math.max(4, Math.min(60, Number(get("pollSeconds", 12)) || 12))
    poll.interval = pollSeconds * 1000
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
    current = queue[0]
    queue = queue.slice(1)
    busy = true
    runner.command = root.ctlArgs(current.args)
    runner.running = true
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
      root.status = parsed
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
    } catch (e) {
      root.lastError = out ? String(out).trim() : "Could not read G95NC status"
      root.ready = false
    }
  }

  function glyphFor(family) {
    if (family === "2pbp") return "󰹑"
    if (family === "3pbp") return "󰍺"
    if (family === "pip") return "󰹙"
    if (family === "single") return "󰍹"
    return "󰍹"
  }

  function setLayout(name) { mutate(["layout", String(name), "--json"]) }
  function setPaneInput(pane, source) { mutate(["pane-input", String(pane), String(source), "--json"]) }
  function setInput(source) { mutate(["input", String(source), "--json"]) }
  function setAudio(pane) { mutate(["audio", String(pane), "--json"]) }
  function setLightPower(value) { mutate(["lighting", "power", String(value), "--json"]) }
  function setLightEffect(value) { mutate(["lighting", "effect", String(value), "--json"]) }
  function setLightColor(value) { mutate(["lighting", "color", String(value), "--json"]) }

  function mutate(args) {
    if (busy && current && JSON.stringify(current.args) === JSON.stringify(args)) return
    enqueue(args, function(code, out, err) {
      if (code !== 0) {
        try {
          var parsed = JSON.parse(out)
          root.lastError = String(parsed.error || err || "Command failed")
        } catch (e) {
          root.lastError = String(err || out || "Command failed").trim()
        }
      }
      root.refresh()
    })
  }

  Process {
    id: runner
    stdout: StdioCollector { id: runnerOut; waitForEnd: true }
    stderr: StdioCollector { id: runnerErr; waitForEnd: true }
    onExited: function(code) {
      var job = root.current
      root.current = null
      root.busy = false
      if (job && job.done) job.done(code, String(runnerOut.text || ""), String(runnerErr.text || ""))
      root.pump()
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
    diagnose()
    refresh()
  }
}
