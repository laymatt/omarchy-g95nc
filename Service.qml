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
  property bool settingsSeen: false
  property int settingsBus: 0
  property bool popoverOpen: false

  // busy stays true while any helper job is in flight. mutating is only
  // writes (layout/input/lighting/config); polling is background status reads.
  // The popover stays clickable while mutating; optimistic state covers the wait.
  property bool busy: false
  property bool mutating: false
  property bool polling: false
  property bool mutateRetrying: false
  property bool ready: false
  property string lastError: ""
  property string writeError: ""
  property string pendingAction: ""
  property string lastTwoWay: ""
  property var status: null
  property var lastGoodStatus: null
  property var lastPaneSources: ({})
  property var diagnostics: null
  property string layoutFamily: "unknown"
  property string layoutLabel: "G95NC"
  property string barGlyph: "󰍹"
  property var pendingDomains: ({})
  property var domainSnapshot: ({})

  property var queue: []
  property var current: null
  property bool jobStarted: false
  property bool finishing: false

  readonly property int closedPollSeconds: 50

  function applySettings(s) {
    function get(k, d) { return s && s[k] !== undefined && s[k] !== null ? s[k] : d }
    var rawBus = get("bus", 0)
    var busText = String(rawBus === null || rawBus === undefined ? "" : rawBus).trim()
    var nextBus = (busText === "" || busText === "0") ? 0 : Math.max(0, Number(busText) || 0)
    // First settings apply with default 0 must not wipe a config-persisted
    // override. A later change to 0 or "" clears the override and returns
    // to auto-detect.
    if (!root.settingsSeen) {
      if (nextBus > 0) bus = nextBus
    } else if (nextBus !== root.settingsBus) {
      bus = nextBus
    }
    root.settingsBus = nextBus
    root.settingsSeen = true
    pollSeconds = Math.max(4, Math.min(60, Number(get("pollSeconds", 12)) || 12))
    root.syncPollInterval()
  }

  function setPopoverOpen(open) {
    root.popoverOpen = !!open
    root.syncPollInterval()
  }

  function syncPollInterval() {
    poll.interval = (root.popoverOpen ? root.pollSeconds : root.closedPollSeconds) * 1000
  }

  function persistBus(n) {
    var text = String(n === null || n === undefined ? "" : n).trim()
    bus = (text === "" || text === "0") ? 0 : Math.max(0, Number(text) || 0)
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
    }, "polling")
    root.syncBusyFlags()
  }

  function ctlArgs(extra) {
    var args = [root.ctl]
    if (root.bus > 0) {
      args.push("--bus")
      args.push(String(root.bus))
    }
    return args.concat(extra)
  }

  function jobKind(args) {
    var cmd = args && args.length ? String(args[0]) : ""
    if (cmd === "layout" || cmd === "pane-input" || cmd === "input" || cmd === "audio" || cmd === "lighting")
      return "mutating"
    if (cmd === "config") {
      var joined = args.join(" ")
      if (joined.indexOf("--set-bus") >= 0 || joined.indexOf("--set-two-way") >= 0)
        return "mutating"
      return "polling"
    }
    if (cmd === "status" || cmd === "detect" || cmd === "diagnose")
      return "polling"
    return "polling"
  }

  function domainFor(args) {
    if (!args || !args.length) return ""
    if (args[0] === "layout") return "layout"
    if (args[0] === "input") return "input"
    if (args[0] === "audio") return "audio"
    if (args[0] === "pane-input") return "pane-input:" + String(args[1] || "")
    if (args[0] === "lighting") {
      if (args[1] === "color") return "color"
      if (args[1] === "effect" || args[1] === "mode") return "effect"
      return "power"
    }
    return String(args[0])
  }

  function isBlank(value) {
    return value === null || value === undefined || value === ""
  }

  function clone(value) {
    if (value === null || value === undefined) return value
    try { return JSON.parse(JSON.stringify(value)) } catch (e) { return value }
  }

  function markPending(domain, on) {
    var next = clone(root.pendingDomains) || ({})
    if (on) next[domain] = true
    else delete next[domain]
    root.pendingDomains = next
  }

  function domainPending(domain) {
    return !!(root.pendingDomains && root.pendingDomains[domain])
  }

  function anyPending() {
    var keys = Object.keys(root.pendingDomains || ({}))
    for (var i = 0; i < keys.length; i++)
      if (root.pendingDomains[keys[i]]) return true
    return false
  }

  function syncBusyFlags() {
    var mut = !!root.mutateRetrying || root.anyPending()
    var pol = false
    function consider(job) {
      if (!job) return
      if (root.jobKind(job.args) === "mutating") mut = true
      else pol = true
    }
    consider(root.current)
    for (var i = 0; i < root.queue.length; i++)
      consider(root.queue[i])
    root.mutating = mut
    root.polling = pol
    root.busy = root.mutating || root.polling
  }

  function enqueue(extra, onDone, kind) {
    var job = { args: extra, done: onDone || null, kind: kind || root.jobKind(extra), domain: root.domainFor(extra) }
    if (job.kind === "mutating") {
      // User clicks jump ahead of queued background polls.
      var next = []
      var inserted = false
      for (var i = 0; i < queue.length; i++) {
        if (!inserted && queue[i].kind !== "mutating") {
          next.push(job)
          inserted = true
        }
        next.push(queue[i])
      }
      if (!inserted) next.push(job)
      queue = next
    } else {
      queue = queue.concat([job])
    }
    syncBusyFlags()
    pump()
  }

  function queueHasDomain(domain) {
    if (root.current && root.current.kind === "mutating" && root.current.domain === domain)
      return true
    for (var i = 0; i < root.queue.length; i++) {
      if (root.queue[i].kind === "mutating" && root.queue[i].domain === domain)
        return true
    }
    return false
  }

  function coalesceMutation(args, onSuccess) {
    var domain = root.domainFor(args)
    var job = { args: args, done: null, kind: "mutating", domain: domain, onSuccess: onSuccess || null }
    job.done = function(code, out, err) { root.finishMutation(job, code, out, err, 0) }
    var next = []
    var replaced = false
    for (var i = 0; i < queue.length; i++) {
      if (!replaced && queue[i].kind === "mutating" && queue[i].domain === domain) {
        next.push(job)
        replaced = true
      } else {
        next.push(queue[i])
      }
    }
    if (!replaced) {
      var prioritized = []
      var inserted = false
      for (var j = 0; j < next.length; j++) {
        if (!inserted && next[j].kind !== "mutating") {
          prioritized.push(job)
          inserted = true
        }
        prioritized.push(next[j])
      }
      if (!inserted) prioritized.push(job)
      next = prioritized
    }
    queue = next
    syncBusyFlags()
    pump()
  }

  function pump() {
    if (current || queue.length === 0) return
    if (runner.running) return
    current = queue[0]
    queue = queue.slice(1)
    jobStarted = false
    finishing = false
    syncBusyFlags()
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
    root.jobStarted = false
    root.syncBusyFlags()
    if (job && job.done) job.done(code, String(out || ""), String(err || ""))
    if (!job || !job.done) root.pendingAction = ""
    root.syncBusyFlags()
    root.pump()
  }

  function refresh() {
    for (var i = 0; i < root.queue.length; i++) {
      if (root.queue[i].args && root.queue[i].args[0] === "status")
        return
    }
    if (root.current && root.current.args && root.current.args[0] === "status")
      return
    enqueue(["status", "--json"], function(code, out) {
      applyStatus(code, out)
    }, "polling")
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
    }, "polling")
  }

  function hasGoodStatus() {
    return !!(root.status && root.status.layout && root.status.layout.family && root.status.layout.family !== "unknown")
  }

  function mergeMapping(previous, incoming, unknownLayout) {
    if (!incoming || typeof incoming !== "object")
      return previous || incoming
    if (!previous || typeof previous !== "object")
      return incoming
    if (unknownLayout && String(incoming.family || "") === "unknown" && String(previous.family || "") !== "unknown" && root.isBlank(incoming.raw))
      return previous
    var merged = clone(previous) || ({})
    for (var key in incoming) {
      if (root.isBlank(incoming[key]) && !root.isBlank(previous[key]))
        continue
      merged[key] = incoming[key]
    }
    return merged
  }

  function mergeLighting(previous, incoming) {
    if (!incoming || typeof incoming !== "object")
      return previous || incoming
    if (!previous || typeof previous !== "object")
      return incoming
    var merged = clone(previous) || ({})
    for (var key in incoming) {
      if (key === "color") {
        if (incoming[key] === null && incoming.colorApplicable === false) {
          var effect = incoming.effect
          if (effect === null || effect === undefined) effect = previous.effect
          var capable = effect === 2 || effect === 3 || effect === 5
          if (capable && previous.color !== null && previous.color !== undefined)
            continue
          merged[key] = null
          continue
        }
        if (root.isBlank(incoming[key]) && !root.isBlank(previous[key]))
          continue
      } else if (key === "effect") {
        if (root.isBlank(incoming[key]) && !root.isBlank(previous[key]))
          continue
      } else if (root.isBlank(incoming[key]) && key !== "colorApplicable" && key !== "coresync" && !root.isBlank(previous[key])) {
        continue
      }
      merged[key] = incoming[key]
    }
    return merged
  }

  function mergePanes(previous, incoming) {
    if (!incoming || typeof incoming !== "object")
      return previous || incoming
    if (!previous || typeof previous !== "object")
      return incoming
    var merged = clone(previous) || ({})
    var names = ["left", "middle", "right", "raw"]
    for (var key in incoming) {
      if (names.indexOf(key) >= 0 && root.isBlank(incoming[key]) && !root.isBlank(previous[key]))
        continue
      if (key === "labels" && incoming.labels) {
        var labels = clone(previous.labels) || ({})
        for (var pane in incoming.labels) {
          if (!root.isBlank(incoming.labels[pane]))
            labels[pane] = incoming.labels[pane]
        }
        merged.labels = labels
        continue
      }
      merged[key] = incoming[key]
    }
    return merged
  }

  function mergeStatus(previous, incoming) {
    if (!incoming || typeof incoming !== "object")
      return previous
    if (!previous || typeof previous !== "object")
      return incoming
    var merged = clone(previous) || ({})
    for (var key in incoming) {
      if (key === "layout" || key === "lighting" || key === "paneSources" || key === "audio" || key === "input")
        continue
      if (root.isBlank(incoming[key]) && !root.isBlank(previous[key]))
        continue
      merged[key] = incoming[key]
    }
    if (!root.domainPending("layout") && incoming.layout)
      merged.layout = root.mergeMapping(previous.layout, incoming.layout, true)
    if (!root.domainPending("audio") && incoming.audio)
      merged.audio = root.mergeMapping(previous.audio, incoming.audio, false)
    if (!root.domainPending("input") && incoming.input)
      merged.input = root.mergeMapping(previous.input, incoming.input, false)
    var lightingPending = root.domainPending("power") || root.domainPending("effect") || root.domainPending("color")
    if (!lightingPending && incoming.lighting)
      merged.lighting = root.mergeLighting(previous.lighting, incoming.lighting)
    var panePending = false
    var pendingKeys = Object.keys(root.pendingDomains || ({}))
    for (var i = 0; i < pendingKeys.length; i++) {
      if (String(pendingKeys[i]).indexOf("pane-input:") === 0 && root.pendingDomains[pendingKeys[i]])
        panePending = true
    }
    if (!panePending && incoming.paneSources)
      merged.paneSources = root.mergePanes(previous.paneSources, incoming.paneSources)
    return merged
  }

  function commitStatus(parsed) {
    var layout = parsed.layout || {}
    if (layout.family && layout.family !== "unknown") {
      root.layoutFamily = String(layout.family)
      root.layoutLabel = String(layout.label || "G95NC")
      root.barGlyph = glyphFor(root.layoutFamily)
    }
    if (parsed.diagnostics) root.diagnostics = parsed.diagnostics
    parsed.paneSources = root.mergePaneSources(parsed.paneSources)
    if (parsed.paneSources) {
      parsed.paneSourcesLive = parsed.paneSources.live === true
      parsed.paneSourcesEstimated = parsed.paneSources.estimated === true
    }
    if (parsed.lighting)
      parsed.lighting = root.normalizeLighting(parsed.lighting)
    root.status = parsed
    if (!root.anyPending())
      root.lastGoodStatus = clone(parsed)
    if (parsed.lastTwoWay) root.lastTwoWay = String(parsed.lastTwoWay)
    if (layout.command === 0x03) root.lastTwoWay = "5050"
    else if (layout.command === 0x04) root.lastTwoWay = "219"
    else if (layout.command === 0x05) root.lastTwoWay = "uneven"
  }

  function applyStatus(code, out) {
    try {
      var parsed = JSON.parse(out)
      var errCode = String(parsed.code || parsed.error_code || "")
      if (parsed.ok === false) {
        // Transient busy during a background poll must not wipe the last
        // good layout/lighting snapshot or flash an error banner.
        if (errCode === "busy") {
          root.pendingAction = ""
          return
        }
        if (root.hasGoodStatus()) {
          if (parsed.error) root.lastError = String(parsed.error)
          if (parsed.diagnostics) root.diagnostics = parsed.diagnostics
          root.pendingAction = ""
          return
        }
        if (parsed.error) {
          root.lastError = String(parsed.error)
          root.ready = false
        }
        if (parsed.diagnostics) root.diagnostics = parsed.diagnostics
        root.pendingAction = ""
        return
      }
      root.lastError = ""
      root.ready = true
      var merged = root.mergeStatus(root.status, parsed)
      root.commitStatus(merged)
      if (!root.anyPending())
        root.pendingAction = ""
    } catch (e) {
      if (!root.hasGoodStatus()) {
        root.lastError = out ? String(out).trim() : "Could not read G95NC status"
        root.ready = false
      }
      if (!root.anyPending())
        root.pendingAction = ""
    }
  }

  function applyMutationResult(parsed) {
    if (!parsed || parsed.ok === false) return
    var incoming = clone(root.status) || ({})
    if (parsed.layout) incoming.layout = parsed.layout
    if (parsed.lighting) incoming.lighting = parsed.lighting
    if (parsed.paneSources) incoming.paneSources = parsed.paneSources
    if (parsed.audio && typeof parsed.audio === "object") incoming.audio = parsed.audio
    if (parsed.input && typeof parsed.input === "object") incoming.input = parsed.input
    if (parsed.lastTwoWay) incoming.lastTwoWay = parsed.lastTwoWay
    if (parsed.paneSourcesLive !== undefined) incoming.paneSourcesLive = parsed.paneSourcesLive
    if (parsed.paneSourcesEstimated !== undefined) incoming.paneSourcesEstimated = parsed.paneSourcesEstimated
    var merged = root.mergeStatus(root.status, incoming)
    // Targeted write results should win for the fields they actually returned.
    if (parsed.layout) merged.layout = root.mergeMapping(merged.layout, parsed.layout, true)
    if (parsed.lighting) merged.lighting = root.mergeLighting(merged.lighting, parsed.lighting)
    if (parsed.paneSources) merged.paneSources = root.mergePanes(merged.paneSources, parsed.paneSources)
    if (parsed.audio && typeof parsed.audio === "object") merged.audio = root.mergeMapping(merged.audio, parsed.audio, false)
    if (parsed.input && typeof parsed.input === "object") merged.input = root.mergeMapping(merged.input, parsed.input, false)
    root.ready = true
    root.commitStatus(merged)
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
      labels: nextLabels,
      marker: merged.marker,
      live: merged.live === true,
      estimated: merged.estimated === true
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
    if (args[0] === "lighting") return "Applying…"
    return "Working…"
  }

  function layoutFromName(name) {
    var map = {
      single: { command: 0x00, family: "single", panes: [], label: "Single", id: "single" },
      pbp: { command: 0x01, family: "2pbp", panes: ["left", "right"], label: "2-way PBP", id: "2pbp" },
      "5050": { command: 0x03, family: "2pbp", panes: ["left", "right"], label: "2-way 50/50", id: "2pbp" },
      "219": { command: 0x04, family: "2pbp", panes: ["left", "right"], label: "2-way 21:9 / 11:9", id: "2pbp" },
      uneven: { command: 0x05, family: "2pbp", panes: ["left", "right"], label: "2-way uneven", id: "2pbp" },
      "3pbp-square": { command: 0x06, family: "3pbp", panes: ["left", "middle", "right"], label: "3PBP square center", id: "3pbp" },
      "3pbp-502525": { command: 0x07, family: "3pbp", panes: ["left", "middle", "right"], label: "3PBP 50/25/25", id: "3pbp" },
      "3pbp-255025": { command: 0x08, family: "3pbp", panes: ["left", "middle", "right"], label: "3PBP 25/50/25", id: "3pbp" },
      "3pbp-252550": { command: 0x09, family: "3pbp", panes: ["left", "middle", "right"], label: "3PBP 25/25/50", id: "3pbp" },
      pip: { command: 0x10, family: "pip", panes: ["left", "right"], label: "PIP", id: "pip" }
    }
    return map[String(name)] || null
  }

  function applyOptimistic(args) {
    var next = clone(root.status) || ({ layout: {}, lighting: {}, paneSources: {}, audio: {}, input: {} })
    if (!root.lastGoodStatus)
      root.lastGoodStatus = clone(root.status)
    var domain = root.domainFor(args)
    var snaps = clone(root.domainSnapshot) || ({})
    if (!snaps[domain])
      snaps[domain] = clone(root.status)
    root.domainSnapshot = snaps
    if (args[0] === "layout") {
      var layout = root.layoutFromName(args[1])
      if (layout) {
        next.layout = layout
        root.layoutFamily = layout.family
        root.layoutLabel = layout.label
        root.barGlyph = glyphFor(layout.family)
      }
    } else if (args[0] === "input") {
      var rawIn = { dp: 0x0F, hdmi1: 0x11, hdmi2: 0x12, hdmi3: 0x32 }[String(args[1])]
      var labelsIn = { dp: "DisplayPort", hdmi1: "HDMI 1", hdmi2: "HDMI 2", hdmi3: "HDMI 3" }
      next.input = { raw: rawIn, label: labelsIn[String(args[1])] || String(args[1]) }
    } else if (args[0] === "audio") {
      var pane = Number(args[1])
      next.audio = { raw: pane, pane: pane, label: { 0: "Left / main", 1: "Middle", 2: "Right" }[pane] }
    } else if (args[0] === "pane-input") {
      var rawPane = { dp: 0x10, hdmi1: 0x00, hdmi2: 0x01, hdmi3: 0x02 }[String(args[2])]
      var panes = clone(next.paneSources) || ({})
      panes[String(args[1])] = rawPane
      panes.labels = panes.labels || ({})
      panes.labels[String(args[1])] = { dp: "DisplayPort", hdmi1: "HDMI 1", hdmi2: "HDMI 2", hdmi3: "HDMI 3" }[String(args[2])]
      next.paneSources = panes
      if (rawPane !== undefined) root.rememberPaneSource(args[1], rawPane)
    } else if (args[0] === "lighting") {
      var lighting = clone(next.lighting) || ({})
      if (args[1] === "power") {
        var manual = String(args[2]) === "manual" || String(args[2]) === "on" || String(args[2]) === "1"
        lighting.power = manual ? 1 : 0
        lighting.powerLabel = manual ? "Manual" : "Off"
        lighting.coresync = false
      } else if (args[1] === "effect" || args[1] === "mode") {
        lighting.effect = Number(args[2])
        lighting.colorApplicable = lighting.power === 1 && (lighting.effect === 2 || lighting.effect === 3 || lighting.effect === 5)
      } else if (args[1] === "color") {
        var effect = lighting.effect === null || lighting.effect === undefined ? null : Number(lighting.effect)
        if (lighting.power === 1 && (effect === 0 || effect === 1 || effect === 4)) {
          lighting.effect = 3
          lighting.effectLabel = "Static"
        }
        lighting.color = Number(args[2])
        lighting.colorApplicable = true
      }
      next.lighting = lighting
    }
    root.status = next
    root.markPending(domain, true)
    root.pendingAction = root.actionLabel(args)
  }

  function revertDomain(domain) {
    var snaps = root.domainSnapshot || ({})
    var snap = snaps[domain] || root.lastGoodStatus
    if (snap) {
      var restored = clone(root.status) || ({})
      if (domain === "layout" && snap.layout) {
        restored.layout = clone(snap.layout)
        root.layoutFamily = String(snap.layout.family || root.layoutFamily)
        root.layoutLabel = String(snap.layout.label || root.layoutLabel)
        root.barGlyph = glyphFor(root.layoutFamily)
      } else if (domain === "input" && snap.input) {
        restored.input = clone(snap.input)
      } else if (domain === "audio" && snap.audio) {
        restored.audio = clone(snap.audio)
      } else if (String(domain).indexOf("pane-input:") === 0 && snap.paneSources) {
        restored.paneSources = clone(snap.paneSources)
      } else if ((domain === "power" || domain === "effect" || domain === "color") && snap.lighting) {
        restored.lighting = clone(snap.lighting)
      }
      root.status = restored
    }
    var nextSnaps = clone(snaps) || ({})
    delete nextSnaps[domain]
    root.domainSnapshot = nextSnaps
    root.markPending(domain, false)
  }

  function setLayout(name) {
    mutate(["layout", String(name), "--json"])
  }
  function setPaneInput(pane, source) {
    mutate(["pane-input", String(pane), String(source), "--json"])
  }
  function setInput(source) { mutate(["input", String(source), "--json"]) }
  function setAudio(pane) { mutate(["audio", String(pane), "--json"]) }
  function setLightPower(value) { mutate(["lighting", "power", String(value), "--json"]) }
  function setLightEffect(value) { mutate(["lighting", "effect", String(value), "--json"]) }
  function setLightColor(value) { mutate(["lighting", "color", String(value), "--json"]) }

  function dismissWriteError() { writeError = "" }

  function mutate(args, onSuccess) {
    root.applyOptimistic(args)
    root.coalesceMutation(args, onSuccess)
  }

  function mutateAttempt(args, onSuccess, attempt) {
    if (attempt === 0 && current && JSON.stringify(current.args) === JSON.stringify(args)) return
    pendingAction = actionLabel(args)
    enqueue(args, function(code, out, err) {
      root.finishMutation({ args: args, onSuccess: onSuccess, domain: root.domainFor(args) }, code, out, err, attempt)
    }, "mutating")
  }

  function finishMutation(job, code, out, err, attempt) {
    var args = job.args
    var parsed = null
    try { parsed = JSON.parse(out) } catch (e) { parsed = null }
    var errCode = parsed ? String(parsed.code || parsed.error_code || "") : ""
    if (code !== 0 && errCode === "busy" && attempt < 2) {
      root.mutateRetrying = true
      root.pendingAction = actionLabel(args)
      root.syncBusyFlags()
      mutateRetry.pending = { args: args, onSuccess: job.onSuccess, attempt: attempt + 1, domain: job.domain }
      mutateRetry.restart()
      return
    }
    root.mutateRetrying = false
    var domain = job.domain || root.domainFor(args)
    if (code !== 0) {
      if (parsed)
        root.writeError = String(parsed.error || err || "Command failed")
      else
        root.writeError = String(err || out || "Command failed").trim()
      root.revertDomain(domain)
      if (!root.anyPending())
        root.pendingAction = ""
    } else {
      root.writeError = ""
      try {
        var okParsed = parsed || JSON.parse(out)
        if (okParsed.lastTwoWay) root.lastTwoWay = String(okParsed.lastTwoWay)
        if (okParsed.paneSources) {
          var src = okParsed.paneSources
          if (src.left !== null && src.left !== undefined) root.rememberPaneSource("left", src.left)
          if (src.middle !== null && src.middle !== undefined) root.rememberPaneSource("middle", src.middle)
          if (src.right !== null && src.right !== undefined) root.rememberPaneSource("right", src.right)
        }
        if (root.queueHasDomain(domain)) {
          // A newer click in this domain is already queued; keep the optimistic value.
          root.pendingAction = root.actionLabel(args)
        } else {
          root.markPending(domain, false)
          root.applyMutationResult(okParsed)
          var snaps = clone(root.domainSnapshot) || ({})
          delete snaps[domain]
          root.domainSnapshot = snaps
        }
      } catch (e2) {
        if (!root.queueHasDomain(domain))
          root.markPending(domain, false)
      }
      if (job.onSuccess) job.onSuccess()
      if (!root.anyPending())
        root.pendingAction = ""
    }
    root.syncBusyFlags()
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
      if (root.current && root.current.domain)
        root.revertDomain(root.current.domain)
      root.finishJob(-1, "", root.writeError)
    }
  }

  Timer {
    id: mutateRetry
    interval: 600
    repeat: false
    property var pending: null
    onTriggered: {
      var job = mutateRetry.pending
      mutateRetry.pending = null
      if (job) root.mutateAttempt(job.args, job.onSuccess, job.attempt)
      else {
        root.mutateRetrying = false
        root.syncBusyFlags()
      }
    }
  }

  Timer {
    id: poll
    interval: root.pollSeconds * 1000
    repeat: true
    running: true
    triggeredOnStart: true
    onTriggered: if (!root.mutating && !root.polling) root.refresh()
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
    root.syncPollInterval()
    enqueue(["config", "--json"], function(code, out) {
      try {
        var parsed = JSON.parse(out)
        var cfg = parsed.config || {}
        if ((!root.bus || root.bus <= 0) && Number(cfg.bus) > 0) root.bus = Number(cfg.bus)
        if (cfg.lastTwoWay) root.lastTwoWay = String(cfg.lastTwoWay)
      } catch (e) {}
    }, "polling")
    diagnose()
    refresh()
  }
}
