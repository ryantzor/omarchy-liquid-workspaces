import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons
import qs.Ui

BarWidget {
  id: root
  moduleName: "omarchy.workspaces"

  // Every monitor has workspaces 1-10 of its own, which Hyprland numbers in a
  // block of ten per monitor: 1-10, 11-20, and so on (see
  // default/hypr/monitor-workspaces.lua). Each bar shows its own monitor's block,
  // numbered 1-10, and the one that monitor shows, whichever monitor has focus.
  readonly property int slots: 10

  readonly property var monitor: {
    var window = root.QsWindow.window
    var screen = window ? window.screen : null
    return screen ? Hyprland.monitorFor(screen) : Hyprland.focusedMonitor
  }
  readonly property string monitorName: root.monitor ? root.monitor.name : ""

  // Connector -> block, from the file Hyprland keeps them in.
  property var blocks: ({})

  function readBlocks(text) {
    var next = {}
    var lines = String(text || "").split("\n")
    for (var i = 0; i < lines.length; i++) {
      var fields = lines[i].split("\t")
      if (fields.length >= 3 && fields[1] !== "") next[fields[1]] = parseInt(fields[0], 10)
    }
    root.blocks = next
  }

  FileView {
    path: (Quickshell.env("XDG_STATE_HOME") || Quickshell.env("HOME") + "/.local/state") + "/omarchy/monitor-workspaces"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.readBlocks(text())
    onLoadFailed: root.readBlocks("")
  }

  function blockOf(id) {
    return Math.floor((id - 1) / root.slots)
  }

  function slotOf(id) {
    return (id - 1) % root.slots + 1
  }

  function activeWorkspaceId() {
    return root.monitor && root.monitor.activeWorkspace ? root.monitor.activeWorkspace.id : -1
  }

  // Until Hyprland has written the file, the workspace a monitor shows is in
  // its own block.
  readonly property int block: {
    var block = root.blocks[root.monitorName]
    if (block !== undefined) return block
    var active = root.activeWorkspaceId()
    return active > 0 ? root.blockOf(active) : 0
  }

  function workspaceById(id) {
    var values = Hyprland.workspaces.values
    for (var i = 0; i < values.length; i++) {
      if (values[i].id === id) return values[i]
    }

    return null
  }

  // The first five of the monitor's own, and any of the rest that exist. After
  // them come workspaces that are only visiting: those of a monitor that is
  // unplugged, which had no room to join this one's.
  function workspaceIds() {
    var base = root.block * root.slots
    var ids = [base + 1, base + 2, base + 3, base + 4, base + 5]
    var guests = []
    var values = Hyprland.workspaces.values

    for (var i = 0; i < values.length; i++) {
      var id = values[i].id
      if (id <= 0) continue
      if (root.blockOf(id) === root.block) {
        if (ids.indexOf(id) === -1) ids.push(id)
      } else if (values[i].monitor && values[i].monitor.name === root.monitorName) {
        guests.push(id)
      }
    }

    ids.sort(function(left, right) { return left - right })
    guests.sort(function(left, right) { return left - right })
    return ids.concat(guests)
  }

  function dispatch(expression) {
    if (root.bar) root.bar.run("hyprctl dispatch " + Util.shellQuote(expression))
  }

  function focusWorkspace(id) {
    if (root.blockOf(id) === root.block) {
      root.dispatch("o.workspaces.focus(" + root.slotOf(id) + ", \"" + root.monitorName + "\")")
    } else {
      root.dispatch("hl.dsp.focus({ workspace = \"" + id + "\" })")
    }
  }

  // A wheel notch moves one entry along the row, and a touchpad adds up its
  // smaller deltas until they make a notch's worth.
  property real wheelAccumulator: 0

  function scrollWorkspaces(delta) {
    var wheel = Util.wheelSteps(root.wheelAccumulator, delta)
    root.wheelAccumulator = wheel.remainder
    if (wheel.steps === 0) return

    // Holds at either end rather than wrapping, so a touchpad swipe that runs
    // long stops on the last workspace.
    var ids = root.workspaceIds()
    var index = ids.indexOf(root.activeWorkspaceId())
    if (index === -1) return
    var target = ids[Util.clamp(index - wheel.steps, 0, ids.length - 1)]
    if (target !== ids[index]) root.focusWorkspace(target)
  }

  // The workspace each monitor shows carries its layout: a square tiles, a
  // circle scrolls, and a triangle floats. Clicking it cycles to the next one,
  // as Super + L does.
  property string activeMode: "dwindle"
  property bool modeStale: false

  function modeGlyph(mode) {
    if (mode === "scrolling") return "󰝥"
    if (mode === "floating") return "󰔶"
    return "󱓻"
  }

  // A layout only changes through the layout commands, which ask for a refresh,
  // or a config reload, so each workspace's mode is read once and cached rather
  // than running the script on every workspace switch.
  property var modeCache: ({})
  property int modeGeneration: 0
  property int modeProcWorkspace: -1
  property int modeProcGeneration: 0

  function showActiveMode() {
    var mode = root.modeCache[root.activeWorkspaceId()]
    if (mode !== undefined) root.activeMode = mode
    else readMode()
  }

  function readMode() {
    if (modeProc.running) {
      root.modeStale = true
      return
    }
    var id = root.activeWorkspaceId()
    if (id === -1) return
    root.modeProcWorkspace = id
    root.modeProcGeneration = root.modeGeneration
    modeProc.command = ["omarchy-hyprland-workspace-layout-current", String(id)]
    modeProc.running = true
  }

  function refresh() {
    root.modeCache = ({})
    root.modeGeneration++
    readMode()
  }

  // The layout commands act on the focused workspace, so a click on another
  // monitor's bar focuses that monitor first.
  function cycleLayout() {
    if (!root.bar) return
    var command = "omarchy-hyprland-workspace-layout-toggle"
    if (root.monitor && !root.monitor.focused) {
      command = "hyprctl dispatch " + Util.shellQuote("hl.dsp.focus({ monitor = \"" + root.monitorName + "\" })") + " >/dev/null && " + command
    }
    root.bar.run(command)
  }

  Component.onCompleted: {
    refresh()
    Qt.callLater(root.waterSync)
  }
  onMonitorChanged: root.showActiveMode()

  Connections {
    target: root.monitor
    function onActiveWorkspaceChanged() { root.showActiveMode() }
  }

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      var name = event ? String(event.name) : ""
      if (name === "configreloaded") root.refresh()
      // Quickshell credits every workspace switch to the focused monitor, as
      // the event doesn't say which one switched, and misses the workspace a
      // monitor falls back to when its own is moved away. Moving workspaces
      // between monitors switches the others, so ask Hyprland for the truth.
      // A workspace that changes number is only learned by asking too. Every
      // bar shares what Hyprland answers, so one asks after a plain switch.
      var switched = name === "workspacev2" && root.monitor !== null && root.monitor.focused
      if (switched || name === "moveworkspacev2" || name === "changeworkspaceid") {
        Hyprland.refreshMonitors()
        Hyprland.refreshWorkspaces()
      }
    }
  }

  Process {
    id: modeProc
    stdout: StdioCollector {
      onStreamFinished: {
        var mode = text.trim()
        // A read that started before a refresh may predate the change.
        if (!mode || root.modeProcGeneration !== root.modeGeneration) return
        root.modeCache[root.modeProcWorkspace] = mode
        if (root.modeProcWorkspace === root.activeWorkspaceId()) root.activeMode = mode
      }
    }
    onExited: {
      if (!root.modeStale) return
      root.modeStale = false
      // Deferred: the process still reports running while it signals exit.
      Qt.callLater(root.showActiveMode)
    }
  }

  // Super + L and the default layout change the mode without a focus change,
  // so they ask every bar to read it again.
  ShellIpc {
    target: "omarchy.workspaces"

    function refresh(): void { root.broadcast("refresh") }
  }

  // ------------------------------------------------------------ workspace dots
  //
  // Each workspace is a dot, coloured from the bar's text color at the first
  // to the accent at the last. The one you are on is the Water Tribe emblem.

  // The preview harness can start before the palette has a value; fall back to
  // the stock colors so the dots and the water still draw.
  readonly property color fg: {
    if (root.bar && root.bar.barForeground !== undefined) return root.bar.barForeground
    var c = Color.foreground
    return c !== undefined ? c : "#d6ccf5"
  }
  readonly property color accentTint: {
    var c = Color.accent
    return c !== undefined ? c : "#2ef2ff"
  }
  readonly property real slotSize: Style.space(22)
  readonly property real thickness: Math.max(8, Math.round(root.barSize * 0.36))
  readonly property real dotSize: Math.max(4, Math.round(root.thickness * 0.55))
  readonly property real trailingGap: root.vertical ? 0 : Style.spaceReal(1.5)

  // Room past the widget's edges for the water.
  readonly property real spill: Style.space(10)

  readonly property var ids: root.workspaceIds()
  readonly property int shownIndex: {
    var active = root.monitor && root.monitor.activeWorkspace ? root.monitor.activeWorkspace.id : -1
    return root.ids.indexOf(active)
  }

  // Dots run from the bar's text color at the first workspace to the accent
  // at the last, and the liquid takes on the color of where it lands.
  function tint(index) {
    var n = root.ids.length
    var k = n > 1 ? index / (n - 1) : 0
    var a = root.fg, b = root.accentTint
    return Qt.rgba(a.r + (b.r - a.r) * k, a.g + (b.g - a.g) * k, a.b + (b.b - a.b) * k, 1)
  }

  function centerOf(index) {
    var item = slots.itemAt(index)
    if (!item) return -1
    return root.vertical ? item.y + item.height / 2 : item.x + item.width / 2
  }

  // ---- attention
  //
  // A workspace glows when something on it wants you: a window that asked
  // for attention (Hyprland's urgent hint), or a herdr agent that is blocked
  // on an answer or finished a turn you have not seen. Blocked and urgent
  // glow in the urgent color; done glows in the dot's own color.

  property var urgentAddresses: ({})
  property var herdr: ({ blocked: 0, done: 0, pids: [] })
  property int attentionRevision: 0

  function setUrgent(address, urgent) {
    var key = String(address || "").toLowerCase().replace(/^0x/, "")
    if (key === "" || (!!root.urgentAddresses[key]) === urgent) return
    var next = ({})
    for (var k in root.urgentAddresses) if (k !== key) next[k] = true
    if (urgent) next[key] = true
    root.urgentAddresses = next
  }

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      var name = event ? String(event.name) : ""
      if (name === "urgent") root.setUrgent(event.data, true)
      else if (name === "activewindowv2" || name === "closewindow") root.setUrgent(event.data, false)
      else if (name === "movewindowv2" || name === "openwindow") attentionBump.restart()
    }
  }

  Timer {
    id: attentionBump
    interval: 150
    onTriggered: {
      Hyprland.refreshToplevels()
      root.attentionRevision++
    }
  }

  // { [workspaceId]: "alert" | "done" }
  readonly property var attention: {
    root.attentionRevision
    var out = ({})
    var herdrPids = root.herdr.pids || []
    var herdrState = root.herdr.blocked > 0 ? "alert" : (root.herdr.done > 0 ? "done" : "")
    var toplevels = Hyprland.toplevels.values
    for (var i = 0; i < toplevels.length; i++) {
      var tl = toplevels[i]
      var ws = tl.workspace
      if (!ws || ws.id <= 0) continue
      var key = String(tl.address || "").toLowerCase().replace(/^0x/, "")
      if (root.urgentAddresses[key]) { out[ws.id] = "alert"; continue }
      var ipc = tl.lastIpcObject
      if (herdrState !== "" && ipc && ipc.pid && herdrPids.indexOf(ipc.pid) !== -1 && out[ws.id] !== "alert")
        out[ws.id] = herdrState
    }
    return out
  }

  readonly property bool glowing: Object.keys(root.attention).length > 0
  onAttentionChanged: canvas.requestPaint()

  property real pulse: 0
  SequentialAnimation on pulse {
    running: root.glowing && !Style.reduceMotion
    loops: Animation.Infinite
    NumberAnimation { from: 0; to: 1; duration: 1100; easing.type: Easing.InOutSine }
    NumberAnimation { from: 1; to: 0; duration: 1100; easing.type: Easing.InOutSine }
  }
  onPulseChanged: canvas.requestPaint()

  Process {
    id: herdrWatch
    command: ["python3", decodeURIComponent(String(Qt.resolvedUrl("herdr-attention.py")).replace(/^file:\/\//, ""))]
    running: true
    stdout: SplitParser {
      onRead: function(line) {
        try {
          var data = JSON.parse(line)
          root.herdr = {
            blocked: Number(data.blocked) || 0,
            done: Number(data.done) || 0,
            pids: Array.isArray(data.pids) ? data.pids.map(Number) : []
          }
          attentionBump.restart()
        } catch (e) {}
      }
    }
    onExited: herdrRestart.restart()
  }

  Timer {
    id: herdrRestart
    interval: 5000
    onTriggered: herdrWatch.running = true
  }

  // Easing shared by the water transition.
  function clamp01(v) { return Math.max(0, Math.min(1, v)) }
  function smooth(a, b, v) { var x = clamp01((v - a) / (b - a)); return x * x * (3 - 2 * x) }
  function easeOut(v) { v = clamp01(v); return 1 - Math.pow(1 - v, 3) }
  function easeInOut(v) { v = clamp01(v); return v < 0.5 ? 4 * v * v * v : 1 - Math.pow(-2 * v + 2, 3) / 2 }
  function qtColor(c, a) { return Qt.rgba(c.r, c.g, c.b, a) }

  // The slots move as the row is laid out; the water measures its place from
  // where the dots ended up.
  function rowMoved() {
    root.waterSync()
    canvas.requestPaint()
  }

  onShownIndexChanged: {
    Qt.callLater(root.rowMoved)
  }
  onIdsChanged: {
    Qt.callLater(root.rowMoved)
  }

  // -------------------------------------------------------------- waterbending
  //
  // The workspace you are on wears the Water Tribe emblem (see
  // paintWaterTribe) on its own. When you switch, water swirls up around the
  // old dot, lashes across the row in an arcing S-shaped whip with a curling
  // tip and a spray of droplets, then bursts around the new emblem and fades
  // away so only the emblem remains.
  //
  // It is drawn in local pixels: u runs along the row (the workspace dots) and
  // v runs across it (down the bar). A vertical bar turns the whole canvas.

  readonly property bool waterOn: root.setting("water", true)
  readonly property color waterDeep: "#07347A"
  readonly property color waterBlue: "#1A83F7"
  readonly property color waterAqua: "#43D4FF"
  readonly property color waterFoam: "#F0FDFF"
  readonly property color waterGlow: "#48C9FF"

  // Size of the transient swirl around the emblem while water gathers and
  // arrives, and how far it swells while gathering.
  readonly property real waterRingRX: 10.2
  readonly property real waterRingRY: 8.6
  readonly property real waterGrowRX: 1.2
  readonly property real waterGrowRY: 0.6

  // off | gather | lash | wrap | rest
  property string waterPhase: "off"
  property real waterT: 0
  property real waterPhaseDur: 0
  property real waterFromU: 0
  property real waterFromV: 0
  property real waterToU: 0
  property real waterToV: 0
  property real waterMassU: 0
  property real waterMassV: 0
  property int waterDir: 1
  property int waterSpinDir: 1
  property real waterDist: 0
  property real waterHead: 0
  property real waterTail: 0
  property real waterCurl: 0
  property real waterCurlStart: 0
  property real waterTailStart: 0
  property real waterLift: 0
  property real waterWave: 0
  property real waterClock: 0
  property real waterDropClock: 0
  property var waterDrops: []
  property int waterWorkspace: -1

  // `omarchy agent look plugin --set previewWater=lash|wrap|gather|rest`
  // draws a still pose without a running transition. previewWaterTo picks the
  // target dot for the still (defaults to two slots away).
  property string previewWater: ""
  property int previewWaterTo: -1

  readonly property int previewSourceIndex: root.shownIndex >= 0 ? root.shownIndex : 0
  readonly property int previewTargetIndex: {
    var count = root.ids.length
    if (count === 0) return -1
    if (root.previewWaterTo >= 0) return Math.max(0, Math.min(count - 1, root.previewWaterTo))
    var source = root.previewSourceIndex
    return source + 2 <= count - 1 ? source + 2 : Math.max(0, source - 2)
  }

  readonly property bool waterAnimating: !Style.reduceMotion
    && ((root.waterPhase !== "off" && root.waterPhase !== "rest") || root.waterDrops.length > 0)

  function waterCross() {
    return (root.vertical ? row.width : row.height) / 2 + root.spill
  }

  function waterRowLen() {
    return root.vertical ? row.height : row.width
  }

  function waterRowThick() {
    return root.vertical ? row.width : row.height
  }

  function waterEnter(phase, duration) {
    root.waterPhase = phase
    root.waterT = 0
    root.waterPhaseDur = duration
    root.waterDropClock = 0
  }

  function waterPlace(index) {
    var u = root.centerOf(index)
    if (u < 0) return
    var c = root.waterCross()
    root.waterFromU = u
    root.waterToU = u
    root.waterMassU = u
    root.waterFromV = c
    root.waterToV = c
    root.waterMassV = c
    root.waterDir = 1
    root.waterSpinDir = 1
    root.waterDist = 0
    root.waterHead = 1
    root.waterTail = 1
    root.waterCurl = 0
    root.waterLift = 0
    root.waterWave = 0
  }

  function waterSync() {
    if (!root.waterOn || Style.reduceMotion) {
      root.waterPhase = "off"
      root.waterDrops = []
      canvas.requestPaint()
      return
    }
    // The preview harness has no bar or monitor: show the resting emblem and
    // skip the transition machinery, so a still never catches a stray switch.
    if (root.bar === null) {
      root.waterPhase = "rest"
      root.waterDrops = []
      root.waterWorkspace = root.activeWorkspaceId()
      if (root.ids.length > 0) root.waterPlace(root.previewSourceIndex)
      canvas.requestPaint()
      return
    }

    var index = root.shownIndex
    if (index < 0) return
    var id = root.activeWorkspaceId()

    if (root.waterPhase === "off") {
      root.waterWorkspace = id
      root.waterPlace(index)
      root.waterPhase = "rest"
      canvas.requestPaint()
      return
    }
    if (id === root.waterWorkspace) {
      // The same workspace: only the row under the water may have moved.
      if (root.waterPhase === "rest") {
        root.waterPlace(index)
        canvas.requestPaint()
      }
      return
    }
    root.waterWorkspace = id
    root.waterGo(index)
  }

  function waterGo(index) {
    var toU = root.centerOf(index)
    if (toU < 0) return
    var c = root.waterCross()
    var airborne = root.waterPhase === "lash" || root.waterPhase === "wrap"
    var fromU = root.waterMassU
    var fromV = root.waterMassV

    if (airborne) {
      // Keep the drop inside the bar so a quick second switch flows straight on
      // from wherever the tip is, without leaving the top of the bar.
      fromV = Math.max(root.spill + 8, Math.min(c + 3, fromV))
    } else {
      fromV = c
    }

    root.waterFromU = fromU
    root.waterFromV = fromV
    root.waterToU = toU
    root.waterToV = c
    root.waterDir = toU >= fromU ? 1 : -1
    root.waterSpinDir = root.waterDir
    root.waterDist = Math.abs(toU - fromU)
    root.waterHead = 0
    root.waterTail = 0
    root.waterCurl = 0
    root.waterLift = 0
    root.waterWave = 0

    if (airborne) {
      // Already in mid-air: bend straight on toward the new dot rather than
      // stopping to gather again.
      root.waterLift = 0.6
      root.waterCurl = 0.35
      root.waterWave = 0.55
      root.waterEnter("lash", Style.duration(Math.round(230 + Math.min(190, root.waterDist * 0.9))))
    } else {
      root.waterMassU = fromU
      root.waterMassV = fromV
      root.waterEnter("gather", Style.duration(root.waterPhase === "gather" ? 150 : 250))
    }
  }

  function waterBeginLash() {
    root.waterHead = 0
    root.waterTail = 0
    root.waterCurl = 0
    root.waterLift = 0.25
    root.waterWave = 0
    root.waterEnter("lash", Style.duration(Math.round(300 + Math.min(230, root.waterDist * 1.1))))
  }

  function waterBeginWrap() {
    root.waterCurlStart = root.waterCurl
    root.waterTailStart = root.waterTail
    root.waterHead = 1
    root.waterMassU = root.waterToU
    root.waterMassV = root.waterToV
    root.waterEnter("wrap", Style.duration(310))
    root.waterSplash()
  }

  function waterAddDrop(u, v, vu, vv, r, ttl) {
    var next = root.waterDrops.slice()
    next.push({ u: u, v: v, vu: vu, vv: vv, r: r, life: 1, decay: 1 / Math.max(0.08, ttl) })
    if (next.length > 60) next = next.slice(next.length - 60)
    root.waterDrops = next
  }

  function waterSpawnTipDrop() {
    var p = root.waterPoint(root.waterHead, true)
    var prev = root.waterPoint(Math.max(0, root.waterHead - 0.04), false)
    var du = p.u - prev.u
    var dv = p.v - prev.v
    var len = Math.sqrt(du * du + dv * dv)
    if (len < 0.001) { du = root.waterDir; dv = 0; len = 1 }
    var tx = du / len
    var ty = dv / len
    var nx = -ty
    var ny = tx
    var kick = (Math.random() - 0.5) * 34
    var along = 10 + Math.random() * 26
    root.waterAddDrop(
      p.u + nx * (Math.random() - 0.5) * 2.2,
      p.v + ny * (Math.random() - 0.5) * 2.2,
      tx * along + nx * kick,
      ty * along + ny * kick - 4,
      0.65 + Math.random() * 0.75,
      0.32 + Math.random() * 0.32
    )
  }

  function waterSplash() {
    for (var i = 0; i < 6; i++) {
      var a = -2.75 + i * 0.42 + (Math.random() - 0.5) * 0.2
      var speed = 14 + Math.random() * 22
      root.waterAddDrop(
        root.waterToU + Math.cos(a) * 5.5,
        root.waterToV + Math.sin(a) * 3.4,
        Math.cos(a) * speed + root.waterSpinDir * 5,
        Math.sin(a) * speed,
        0.65 + Math.random() * 0.65,
        0.28 + Math.random() * 0.28
      )
    }
  }

  function waterStepDrops(dt) {
    if (root.waterDrops.length === 0) return
    var next = []
    var rowLen = root.waterRowLen()
    var top = root.spill + 0.9
    var bottom = root.spill + root.waterRowThick() - 0.9
    var left = 1.4 - root.spill
    var right = rowLen + root.spill - 1.4

    for (var i = 0; i < root.waterDrops.length; i++) {
      var d = root.waterDrops[i]
      d.vu *= Math.pow(0.22, dt)
      d.vv *= Math.pow(0.45, dt)
      d.vv += 88 * dt
      d.u += d.vu * dt
      d.v += d.vv * dt
      if (d.v < top) { d.v = top; d.vv = Math.abs(d.vv) * 0.24 }
      else if (d.v > bottom) { d.v = bottom; d.vv = -Math.abs(d.vv) * 0.18 }
      if (d.u < left) { d.u = left; d.vu = Math.abs(d.vu) * 0.25 }
      else if (d.u > right) { d.u = right; d.vu = -Math.abs(d.vu) * 0.25 }
      d.life -= dt * d.decay
      if (d.life > 0) next.push(d)
    }
    root.waterDrops = next
  }

  function waterTick(dt) {
    if (root.waterPhase === "off") return
    if (root.waterPhase === "rest" && root.waterDrops.length === 0) return

    root.waterClock += dt
    root.waterStepDrops(dt)
    if (root.waterPhase === "rest") return

    root.waterT = Math.min(1, root.waterT + dt * 1000 / Math.max(1, root.waterPhaseDur))
    var t = root.waterT

    if (root.waterPhase === "gather") {
      root.waterMassU = root.waterFromU
      root.waterMassV = root.waterFromV
      if (t >= 1) root.waterBeginLash()
      return
    }

    if (root.waterPhase === "lash") {
      // The head shoots ahead quickly and eases into the new dot; the tail
      // lingers at the old dot, then begins to pour across after it.
      root.waterHead = 1 - Math.pow(1 - t, 2.2)
      root.waterTail = 0.2 * root.smooth(0.62, 1.0, t)
      root.waterLift = 0.25 + 0.75 * root.easeOut(Math.min(1, t / 0.46))
      root.waterWave = 0.25 + t * 2.15
      root.waterCurl = root.smooth(0.16, 0.52, t) * (1 - 0.28 * root.smooth(0.82, 1.0, t))

      var p = root.waterPoint(root.waterHead, true)
      root.waterMassU = p.u
      root.waterMassV = p.v

      root.waterDropClock += dt
      if (t > 0.07 && t < 0.92 && root.waterDropClock >= 0.05) {
        root.waterDropClock = 0
        root.waterSpawnTipDrop()
        if (Math.random() < 0.4) root.waterSpawnTipDrop()
      }
      if (t >= 1) root.waterBeginWrap()
      return
    }

    if (root.waterPhase === "wrap") {
      root.waterHead = 1
      root.waterTail = root.waterTailStart + (1 - root.waterTailStart) * root.easeInOut(t)
      root.waterCurl = root.waterCurlStart * (1 - root.smooth(0, 0.42, t))
      root.waterLift = 1 - 0.22 * root.smooth(0, 0.85, t)
      root.waterWave = 2.4 + t * 0.55
      if (t >= 1) {
        root.waterPhase = "rest"
        root.waterT = 0
        root.waterCurl = 0
        root.waterLift = 0
        root.waterHead = 1
        root.waterTail = 1
        root.waterPlace(root.shownIndex)
      }
    }
  }

  // ------------------------------------------------------------- water geometry

  // A point on the whip, s = 0 at the source and s = 1 at the target dot. The
  // arc rises between the dots, with a travelling sway and a tip that curls up
  // and slightly back while it is lashing.
  function waterPointFor(st, s, useCurl) {
    var c = root.clamp01(s)
    var room = Math.max(4, Math.min(st.fromV, st.toV) - root.spill - 1.5)
    var amp = Math.min(8.2, room * 0.72) * st.lift
    var arch = Math.sin(Math.PI * Math.pow(c, 0.88))
    var sinPi = Math.sin(Math.PI * c)
    var sway = Math.sin(2 * Math.PI * c + st.wave) * sinPi
    var u = st.fromU + (st.toU - st.fromU) * c
    var v = st.fromV + (st.toV - st.fromV) * c - amp * (arch * 0.88 + sway * 0.28)
    var k = useCurl ? st.curl * root.smooth(0.72, 1.0, c) : 0
    if (k > 0) {
      u -= st.dir * k * Math.min(4.2, 2.4 + st.dist * 0.05)
      v -= k * amp * 0.85
    }
    return { u: u, v: v }
  }

  function waterPoint(s, useCurl) {
    return root.waterPointFor({
      fromU: root.waterFromU, fromV: root.waterFromV, toU: root.waterToU, toV: root.waterToV,
      dir: root.waterDir, dist: root.waterDist, curl: root.waterCurl, lift: root.waterLift,
      wave: root.waterWave
    }, s, useCurl)
  }

  // Half-width of the ribbon at q = 0 (tail) .. 1 (head): thick in the wake,
  // slimmer along the body, with a rounded bulb of water at the tip.
  function waterWidthAt(q, boost) {
    var edge = root.smooth(0, 0.10, q)
    var taper = 2.25 + (0.95 - 2.25) * q
    var bulb = 0.95 * Math.sin(Math.PI * root.smooth(0.76, 1.0, q))
    return Math.max(0.55, (taper * (0.42 + 0.58 * edge) + bulb) * boost)
  }

  function waterBodyColor(q) {
    var a = root.waterBlue
    var b = root.waterAqua
    var k = q / 0.56
    if (q >= 0.56) {
      a = root.waterAqua
      b = root.waterFoam
      k = (q - 0.56) / 0.44
    }
    return Qt.rgba(a.r + (b.r - a.r) * k, a.g + (b.g - a.g) * k, a.b + (b.b - a.b) * k, 1)
  }

  function traceArc(ctx, rx, ry, a0, a1, steps) {
    ctx.beginPath()
    for (var i = 0; i <= steps; i++) {
      var a = a0 + (a1 - a0) * i / steps
      var x = Math.cos(a) * rx
      var y = Math.sin(a) * ry
      if (i === 0) ctx.moveTo(x, y)
      else ctx.lineTo(x, y)
    }
  }

  // A curling breaker that rises off the ring's upper-left shoulder, rolls over
  // the top and hooks back down on the right. Fits inside a 26px bar.
  function traceCrest(ctx, k) {
    ctx.beginPath()
    ctx.moveTo(-7.2 * k, -5.7 * k)
    ctx.bezierCurveTo(-5.2 * k, -9.0 * k, -0.8 * k, -10.9 * k, 4.0 * k, -9.7 * k)
    ctx.bezierCurveTo(7.2 * k, -8.8 * k, 9.5 * k, -6.7 * k, 8.6 * k, -4.4 * k)
    ctx.bezierCurveTo(8.0 * k, -3.2 * k, 6.6 * k, -3.0 * k, 5.5 * k, -3.8 * k)
  }

  function strokeSegment(ctx, x0, y0, x1, y1, width, style) {
    ctx.strokeStyle = style
    ctx.lineWidth = width
    ctx.beginPath()
    ctx.moveTo(x0, y0)
    ctx.lineTo(x1, y1)
    ctx.stroke()
  }

  // ----------------------------------------------------------------- painting

  function paintRing(ctx, cu, cv, rx, ry, rotation, crestScale, extra, alpha, swirlSeed) {
    if (alpha <= 0.01) return
    var x = root.spill + cu

    // Soft underwater glow behind the ring.
    var haloR = rx + 2.8
    var halo = ctx.createRadialGradient(x, cv, 0, x, cv, haloR)
    halo.addColorStop(0, root.qtColor(root.waterAqua, 0.26 * alpha))
    halo.addColorStop(0.58, root.qtColor(root.waterGlow, 0.11 * alpha))
    halo.addColorStop(1, root.qtColor(root.waterGlow, 0))
    ctx.fillStyle = halo
    ctx.beginPath()
    ctx.ellipse(x - haloR, cv - haloR, haloR * 2, haloR * 2)
    ctx.fill()

    ctx.save()
    ctx.translate(x, cv)
    ctx.rotate(rotation)
    ctx.lineCap = "round"
    ctx.lineJoin = "round"

    // Extra spiral wisps while the water gathers or spins down. They stay
    // tight to the ring so they never leave the bar on the way round.
    if (extra > 0.01) {
      ctx.strokeStyle = root.qtColor(root.waterAqua, 0.52 * extra * alpha)
      ctx.lineWidth = 1.05
      root.traceArc(ctx, rx + 1.15, ry + 0.85, swirlSeed + 0.35, swirlSeed + 1.95, 18)
      ctx.stroke()

      ctx.strokeStyle = Qt.rgba(1, 1, 1, 0.56 * extra * alpha)
      ctx.lineWidth = 0.75
      root.traceArc(ctx, rx + 0.65, ry + 0.48, swirlSeed + 2.7, swirlSeed + 3.7, 14)
      ctx.stroke()

      ctx.strokeStyle = root.qtColor(root.waterBlue, 0.55 * extra * alpha)
      ctx.lineWidth = 1.35
      root.traceArc(ctx, rx + 1.25, ry + 0.95, swirlSeed + 4.1, swirlSeed + 4.85, 10)
      ctx.stroke()
    }

    // Main body of the ring, open on the left where the crest rises.
    var a0 = -2.45
    var a1 = 2.4
    ctx.strokeStyle = root.qtColor(root.waterGlow, 0.18 * alpha)
    ctx.lineWidth = 5.2
    root.traceArc(ctx, rx, ry, a0, a1, 30)
    ctx.stroke()

    ctx.strokeStyle = root.qtColor(root.waterDeep, 0.62 * alpha)
    ctx.lineWidth = 3.1
    root.traceArc(ctx, rx, ry, a0, a1, 30)
    ctx.stroke()

    var grad = ctx.createLinearGradient(-rx, -ry, rx, ry)
    grad.addColorStop(0, root.qtColor(root.waterBlue, 0.95 * alpha))
    grad.addColorStop(0.45, root.qtColor(root.waterAqua, alpha))
    grad.addColorStop(1, root.qtColor(root.waterFoam, alpha))
    ctx.strokeStyle = grad
    ctx.lineWidth = 2.0
    root.traceArc(ctx, rx, ry, a0, a1, 30)
    ctx.stroke()

    // Wet highlight along the top-right shoulder.
    ctx.strokeStyle = Qt.rgba(1, 1, 1, 0.82 * alpha)
    ctx.lineWidth = 0.62
    root.traceArc(ctx, rx - 0.15, ry - 0.42, -2.05, -0.15, 16)
    ctx.stroke()

    // Crest: a curling breaker rising off the ring's upper-left shoulder.
    if (crestScale > 0.01) {
      var k = crestScale
      ctx.strokeStyle = root.qtColor(root.waterDeep, 0.64 * alpha)
      ctx.lineWidth = 3.0
      root.traceCrest(ctx, k)
      ctx.stroke()

      var crestGrad = ctx.createLinearGradient(-8 * k, -11 * k, 9 * k, -3 * k)
      crestGrad.addColorStop(0, root.qtColor(root.waterBlue, 0.96 * alpha))
      crestGrad.addColorStop(0.55, root.qtColor(root.waterAqua, alpha))
      crestGrad.addColorStop(1, root.qtColor(root.waterFoam, alpha))
      ctx.strokeStyle = crestGrad
      ctx.lineWidth = 1.85
      root.traceCrest(ctx, k)
      ctx.stroke()

      ctx.strokeStyle = Qt.rgba(1, 1, 1, 0.86 * alpha)
      ctx.lineWidth = 0.56
      ctx.beginPath()
      ctx.moveTo(-5.9 * k, -7.4 * k)
      ctx.bezierCurveTo(-4.2 * k, -9.3 * k, -1.0 * k, -10.2 * k, 2.2 * k, -9.7 * k)
      ctx.stroke()

      // Curled-over tip catching the light.
      ctx.fillStyle = Qt.rgba(1, 1, 1, 0.9 * alpha)
      ctx.beginPath()
      ctx.arc(8.0 * k, -4.1 * k, 0.72, 0, Math.PI * 2)
      ctx.fill()
    }

    // A couple of stray droplets hovering off the crest.
    ctx.fillStyle = root.qtColor(root.waterFoam, 0.85 * alpha)
    ctx.beginPath()
    ctx.arc(11.6, -8.7, 0.88, 0, Math.PI * 2)
    ctx.fill()
    ctx.fillStyle = root.qtColor(root.waterAqua, 0.8 * alpha)
    ctx.beginPath()
    ctx.arc(12.2, -6.2, 0.6, 0, Math.PI * 2)
    ctx.fill()

    ctx.restore()
  }

  function paintGather(ctx, cu, cv, t, alpha, spinDir) {
    var w = root.clamp01(t)
    var e = root.easeOut(w)
    var rx = root.waterRingRX + root.waterGrowRX * e
    var ry = root.waterRingRY + root.waterGrowRY * e
    var rotation = spinDir * 2.4 * Math.PI * Math.pow(w, 1.6)
    var crest = 1 + 0.1 * Math.sin(Math.PI * w)
    var extra = Math.sin(Math.PI * w)
    // There is no ring at rest, so the swirl fades in as it gathers.
    var fade = root.smooth(0.0, 0.28, w)
    root.paintRing(ctx, cu, cv, rx, ry, rotation, crest, extra, alpha * fade, spinDir * w * 5.2)
  }

  function paintLashGather(ctx, cu, cv, t, alpha, spinDir) {
    var rx = root.waterRingRX + root.waterGrowRX
    var ry = root.waterRingRY + root.waterGrowRY
    var rotation = spinDir * (2.4 * Math.PI + t * 5.0)
    var extra = Math.sin(Math.PI * root.clamp01(t / 0.36))
    root.paintRing(ctx, cu, cv, rx, ry, rotation, 1, extra, alpha, spinDir * (5.2 + t * 8))
  }

  function paintWrapRing(ctx, cu, cv, t, spinDir) {
    var w = root.clamp01(t)
    var e = root.easeOut(w)
    // The arrival swirl tightens around the emblem and fades away completely,
    // leaving just the emblem on the selected workspace.
    var rx = root.waterRingRX + root.waterGrowRX * (1 - e) - 1.6 * root.smooth(0.35, 1.0, w)
    var ry = root.waterRingRY + root.waterGrowRY * (1 - e) - 1.2 * root.smooth(0.35, 1.0, w)
    var rotation = spinDir * 2 * Math.PI * (1 - e)
    var crest = (1 + 0.1 * Math.sin(Math.PI * w)) * (1 - 0.35 * root.smooth(0.45, 1.0, w))
    var extra = 1 - root.smooth(0, 0.72, w)
    var alpha = 1 - root.smooth(0.58, 1.0, w)
    root.paintRing(ctx, cu, cv, rx, ry, rotation, crest, extra, alpha, spinDir * (2.5 - w * 1.2))
  }

  function paintStream(ctx, st) {
    var span = st.head - st.tail
    if (span <= 0.004 || st.alpha <= 0.01) return

    var N = 34
    var pts = []
    for (var i = 0; i <= N; i++) {
      var q = i / N
      var p = root.waterPointFor(st, st.tail + span * q, true)
      pts.push({ u: p.u, v: p.v })
    }

    var boost = 1 + 0.22 * (1 - span)
    ctx.lineCap = "round"
    ctx.lineJoin = "round"

    // Luminous halo around the whole ribbon.
    for (i = 1; i <= N; i++) {
      q = (i - 0.5) / N
      var w = root.waterWidthAt(q, boost) * 2
      root.strokeSegment(ctx, root.spill + pts[i - 1].u, pts[i - 1].v, root.spill + pts[i].u, pts[i].v,
        w + 4.4, root.qtColor(root.waterGlow, 0.13 * st.alpha))
    }

    // Deep-water edge so the ribbon reads on any bar colour.
    for (i = 1; i <= N; i++) {
      q = (i - 0.5) / N
      w = root.waterWidthAt(q, boost) * 2
      root.strokeSegment(ctx, root.spill + pts[i - 1].u, pts[i - 1].v, root.spill + pts[i].u, pts[i].v,
        w + 1.9, root.qtColor(root.waterDeep, 0.64 * st.alpha))
    }

    // Body: deep blue in the wake, bright aqua and foam at the leading edge.
    for (i = 1; i <= N; i++) {
      q = (i - 0.5) / N
      w = root.waterWidthAt(q, boost) * 2
      var col = root.waterBodyColor(q)
      root.strokeSegment(ctx, root.spill + pts[i - 1].u, pts[i - 1].v, root.spill + pts[i].u, pts[i].v,
        w, Qt.rgba(col.r, col.g, col.b, (0.86 + 0.14 * q) * st.alpha))
    }

    // Wet highlight riding the upper edge.
    var prevX = 0
    var prevY = 0
    var havePrev = false
    for (i = 1; i <= N; i++) {
      q = (i - 0.5) / N
      var dx = pts[i].u - pts[i - 1].u
      var dy = pts[i].v - pts[i - 1].v
      var len = Math.sqrt(dx * dx + dy * dy)
      if (len < 0.0001) continue
      var nx = -dy / len
      var ny = dx / len
      if (ny > 0) { nx = -nx; ny = -ny }
      var off = root.waterWidthAt(q, boost) * 0.34
      var hx = root.spill + pts[i].u + nx * off
      var hy = pts[i].v + ny * off
      if (havePrev) {
        var ha = root.smooth(0.08, 0.2, q) * (1 - root.smooth(0.86, 0.98, q)) * st.alpha
        if (ha > 0.01) {
          root.strokeSegment(ctx, prevX, prevY, hx, hy, Math.max(0.45, root.waterWidthAt(q, boost) * 0.54),
            Qt.rgba(1, 1, 1, 0.82 * ha))
        }
      }
      prevX = hx
      prevY = hy
      havePrev = true
    }

    // Braided second strand, a lighter current weaving under the main whip.
    var N2 = 24
    var s0 = null
    for (i = 0; i <= N2; i++) {
      var tq = i / N2
      var p2 = root.waterPointFor(st, st.tail + span * tq, true)
      var phase2 = tq * Math.PI * 2.5 + st.wave * 1.7 + 0.6
      var cur = {
        u: p2.u + st.dir * Math.cos(phase2) * 1.1,
        v: p2.v + (0.35 + 0.65 * Math.abs(Math.sin(phase2))) * (1.3 + 1.3 * tq)
      }
      if (s0 !== null) {
        var fa = root.smooth(0.03, 0.16, tq) * (1 - root.smooth(0.88, 1.0, tq)) * st.alpha
        var ww = 0.85 + 1.05 * tq
        root.strokeSegment(ctx, root.spill + s0.u, s0.v, root.spill + cur.u, cur.v, ww + 2.2,
          root.qtColor(root.waterGlow, 0.12 * fa))
        root.strokeSegment(ctx, root.spill + s0.u, s0.v, root.spill + cur.u, cur.v, ww,
          root.qtColor(root.waterAqua, 0.68 * fa))
        root.strokeSegment(ctx, root.spill + s0.u, s0.v - 0.25, root.spill + cur.u, cur.v - 0.25,
          Math.max(0.35, ww * 0.38), Qt.rgba(1, 1, 1, 0.5 * fa))
      }
      s0 = cur
    }

    // Foam flecks racing along the crest.
    for (var k = 0; k < 3; k++) {
      var f = (k * 0.31 + root.waterClock * 1.15) % 1
      if (f < 0.08 || f > 0.92) continue
      var fi = f * N
      var i0 = Math.floor(fi)
      var i1 = Math.min(N, i0 + 1)
      var mix = fi - i0
      var fu = pts[i0].u + (pts[i1].u - pts[i0].u) * mix
      var fv = pts[i0].v + (pts[i1].v - pts[i0].v) * mix - root.waterWidthAt(f, boost) * 0.5
      ctx.fillStyle = Qt.rgba(1, 1, 1, 0.82 * st.alpha * Math.sin(Math.PI * f))
      ctx.beginPath()
      ctx.arc(root.spill + fu, fv, 0.62 + 0.22 * k, 0, Math.PI * 2)
      ctx.fill()
    }
  }

  function paintDrop(ctx, u, v, vu, vv, r, alpha) {
    if (alpha <= 0.01) return
    var speed = Math.sqrt(vu * vu + vv * vv)
    var stretch = 1 + Math.min(1.0, speed * 0.026)
    ctx.save()
    ctx.translate(root.spill + u, v)
    if (speed > 0.5) ctx.rotate(Math.atan2(vv, vu))
    ctx.fillStyle = root.qtColor(root.waterDeep, 0.55 * alpha)
    ctx.beginPath()
    ctx.ellipse(-(r * stretch + 0.65), -(r + 0.65), (r * stretch + 0.65) * 2, (r + 0.65) * 2)
    ctx.fill()
    ctx.fillStyle = root.qtColor(root.waterAqua, 0.95 * alpha)
    ctx.beginPath()
    ctx.ellipse(-r * stretch, -r, r * stretch * 2, r * 2)
    ctx.fill()
    ctx.fillStyle = Qt.rgba(1, 1, 1, 0.9 * alpha)
    ctx.beginPath()
    ctx.arc(-r * 0.15, -r * 0.25, Math.max(0.32, r * 0.36), 0, Math.PI * 2)
    ctx.fill()
    ctx.restore()
  }

  function paintDrops(ctx) {
    for (var i = 0; i < root.waterDrops.length; i++) {
      var d = root.waterDrops[i]
      var life = root.clamp01(d.life)
      root.paintDrop(ctx, d.u, d.v, d.vu, d.vv, d.r * (0.55 + 0.45 * life), Math.min(1, life * 1.5))
    }
  }

  // ------------------------------------------------------------ water tribe mark
  //
  // The active workspace wears the Water Tribe emblem instead of a plain dot:
  // a white waning crescent moon (Tui) wrapped around a blue ocean disc (La)
  // carrying three white waves. It is drawn about 13px across, inside the ring.

  function paintWaterTribe(ctx, cu, cv, alpha) {
    if (alpha <= 0.01) return
    var R = 6.0
    var ir = R - 1.0
    var ix = R - ir
    var x = root.spill + cu

    ctx.save()
    ctx.translate(x, cv)

    // Deep fringe so the badge holds its edge on any bar colour.
    ctx.fillStyle = root.qtColor(root.waterDeep, 0.86 * alpha)
    ctx.beginPath()
    ctx.arc(0, 0, R + 0.65, 0, Math.PI * 2)
    ctx.fill()

    // The moon: an ice-white disc, most of which the ocean covers below.
    var moon = ctx.createLinearGradient(-R, -R, R * 0.4, R)
    moon.addColorStop(0, Qt.rgba(1, 1, 1, alpha))
    moon.addColorStop(0.55, root.qtColor(root.waterFoam, alpha))
    moon.addColorStop(1, Qt.rgba(0.72, 0.92, 1, alpha))
    ctx.fillStyle = moon
    ctx.beginPath()
    ctx.arc(0, 0, R, 0, Math.PI * 2)
    ctx.fill()

    // The ocean: pushed right, leaving the waning crescent showing on the
    // left and a hairline of moon around the top and bottom.
    var ocean = ctx.createLinearGradient(ix - ir, -ir, ix + ir, ir)
    ocean.addColorStop(0, root.qtColor(root.waterDeep, alpha))
    ocean.addColorStop(0.42, root.qtColor(root.waterBlue, alpha))
    ocean.addColorStop(1, Qt.rgba(0.35, 0.84, 1, alpha))
    ctx.fillStyle = ocean
    ctx.beginPath()
    ctx.arc(ix, 0, ir, 0, Math.PI * 2)
    ctx.fill()

    // Three rippling ocean waves, clipped to the ocean disc.
    ctx.save()
    ctx.beginPath()
    ctx.arc(ix, 0, ir - 0.15, 0, Math.PI * 2)
    ctx.clip()
    ctx.lineCap = "round"
    ctx.lineJoin = "round"
    ctx.strokeStyle = root.qtColor(root.waterFoam, 0.97 * alpha)
    ctx.lineWidth = 0.95
    var ys = [-2.6, 0, 2.6]
    var wl = 7.9
    var x0 = ix - wl / 2
    for (var row = 0; row < ys.length; row++) {
      ctx.beginPath()
      var steps = 20
      for (var i = 0; i <= steps; i++) {
        var t = i / steps
        var wx = x0 + wl * t
        var wy = ys[row] - 0.62 * Math.sin(t * Math.PI * 3)
        if (i === 0) ctx.moveTo(wx, wy)
        else ctx.lineTo(wx, wy)
      }
      ctx.stroke()
    }
    ctx.restore()

    // Rim: deep outer line, then a wet sliver of light along the top-left.
    ctx.strokeStyle = root.qtColor(root.waterDeep, 0.92 * alpha)
    ctx.lineWidth = 1.1
    ctx.beginPath()
    ctx.arc(0, 0, R, 0, Math.PI * 2)
    ctx.stroke()
    ctx.strokeStyle = Qt.rgba(1, 1, 1, 0.7 * alpha)
    ctx.lineWidth = 0.5
    ctx.beginPath()
    ctx.arc(0, 0, R - 0.55, -2.55, -1.15)
    ctx.stroke()

    ctx.restore()
  }

  function paintPreviewWater(ctx, cross) {
    var pose = root.previewWater
    if (root.ids.length === 0) return
    var fromU = root.centerOf(root.previewSourceIndex)
    if (fromU < 0) return
    var toU = root.centerOf(root.previewTargetIndex >= 0 ? root.previewTargetIndex : root.previewSourceIndex)
    if (toU < 0) toU = fromU

    if (pose === "rest" || pose === "") return
    if (pose === "gather") {
      root.paintGather(ctx, fromU, cross, 0.72, 1, 1)
      return
    }

    var st = {
      fromU: fromU, fromV: cross, toU: toU, toV: cross,
      dir: toU >= fromU ? 1 : -1, dist: Math.abs(toU - fromU),
      head: 0.72, tail: 0.05, curl: 0.9, lift: 1, wave: 1.15, alpha: 1
    }
    if (pose === "gatherlash") {
      root.paintLashGather(ctx, fromU, cross, 0.16, 0.65, st.dir)
    }
    if (pose === "wrap" || pose === "splash") {
      st.head = 1
      st.tail = pose === "splash" ? 0.34 : 0.62
      st.curl = pose === "splash" ? 0.55 : 0.22
      st.lift = 0.9
      st.wave = 2.1
    }

    root.paintStream(ctx, st)

    if (pose === "wrap" || pose === "splash") {
      root.paintWrapRing(ctx, toU, cross, pose === "splash" ? 0.12 : 0.66, st.dir)
    }

    // A few hand-placed droplets so still previews show the spray.
    var p1 = root.waterPointFor(st, Math.max(0.05, st.head - 0.08), true)
    var p2 = root.waterPointFor(st, Math.max(0.05, st.head - 0.22), true)
    var p3 = root.waterPointFor(st, Math.max(0.05, st.head - 0.4), true)
    root.paintDrop(ctx, p1.u - st.dir * 1.5, p1.v - 4.2, st.dir * 26, -10, 1.15, 0.92)
    root.paintDrop(ctx, p2.u - st.dir * 1.0, p2.v + 3.2, st.dir * 18, 10, 0.95, 0.86)
    root.paintDrop(ctx, p3.u + st.dir * 1.0, p3.v - 3.0, st.dir * 12, -6, 0.8, 0.82)
    root.paintDrop(ctx, p1.u + st.dir * 4.5, p1.v + 2.6, st.dir * 34, 6, 0.9, 0.88)
  }

  function paintWater(ctx, cross) {
    if (root.previewWater !== "") {
      root.paintPreviewWater(ctx, cross)
      return
    }
    if (!root.waterOn || Style.reduceMotion) return
    var phase = root.waterPhase
    if (phase === "off") return

    // At rest the workspace shows only its Water Tribe emblem. Any droplets
    // still fading from the arrival finish their fall here.
    if (phase === "rest") {
      root.paintDrops(ctx)
      return
    }

    if (phase === "gather") {
      root.paintGather(ctx, root.waterFromU, root.waterFromV, root.waterT, 1, root.waterSpinDir)
    } else if (phase === "lash") {
      var ga = 1 - root.smooth(0, 0.36, root.waterT)
      if (ga > 0.01) root.paintLashGather(ctx, root.waterFromU, root.waterFromV, root.waterT, ga, root.waterSpinDir)
      root.paintStream(ctx, {
        fromU: root.waterFromU, fromV: root.waterFromV, toU: root.waterToU, toV: root.waterToV,
        dir: root.waterDir, dist: root.waterDist, head: root.waterHead, tail: root.waterTail,
        curl: root.waterCurl, lift: root.waterLift, wave: root.waterWave, alpha: 1
      })
    } else if (phase === "wrap") {
      root.paintStream(ctx, {
        fromU: root.waterFromU, fromV: root.waterFromV, toU: root.waterToU, toV: root.waterToV,
        dir: root.waterDir, dist: root.waterDist, head: root.waterHead, tail: root.waterTail,
        curl: root.waterCurl, lift: root.waterLift, wave: root.waterWave, alpha: 1
      })
      root.paintWrapRing(ctx, root.waterToU, root.waterToV, root.waterT, root.waterSpinDir)
    }
    root.paintDrops(ctx)
  }

  FrameAnimation {
    running: root.waterAnimating
    onTriggered: {
      root.waterTick(Math.min(0.05, frameTime))
      canvas.requestPaint()
    }
  }

  implicitWidth: (root.vertical ? root.barSize : row.implicitWidth) + trailingGap
  implicitHeight: root.vertical ? row.implicitHeight : root.barSize

  Canvas {
    id: canvas
    // Room past the widget's edges for the water.
    readonly property real spill: root.spill
    x: -spill
    y: -spill
    width: row.width + spill * 2
    height: row.height + spill * 2
    renderStrategy: Canvas.Cooperative

    onPaint: {
      var ctx = getContext("2d")
      ctx.reset()
      ctx.clearRect(0, 0, width, height)
      var cross = (root.vertical ? row.width : row.height) / 2 + spill
      // Draw along u (the row) and v (across it); a vertical bar turns it.
      if (root.vertical) {
        ctx.translate(width, 0)
        ctx.rotate(Math.PI / 2)
      }
      // Glow behind workspaces that want attention, breathing with pulse.
      for (var g = 0; g < root.ids.length; g++) {
        var kind = root.attention[root.ids[g]]
        if (!kind) continue
        var gc = root.centerOf(g)
        if (gc < 0) continue
        var col = kind === "alert" ? Color.urgent : root.tint(g)
        var reach = root.dotSize / 2 + root.thickness * (0.7 + 0.35 * root.pulse)
        var grad = ctx.createRadialGradient(spill + gc, cross, 0, spill + gc, cross, reach)
        grad.addColorStop(0, Qt.rgba(col.r, col.g, col.b, 0.85))
        grad.addColorStop(0.45, Qt.rgba(col.r, col.g, col.b, 0.35 + 0.25 * root.pulse))
        grad.addColorStop(1, Qt.rgba(col.r, col.g, col.b, 0))
        ctx.fillStyle = grad
        ctx.beginPath()
        ctx.ellipse(spill + gc - reach, cross - reach, reach * 2, reach * 2)
        ctx.fill()
      }

      // Dots, except the active workspace, which wears the Water Tribe emblem.
      // In the preview harness (no bar) the emblem sits on the source dot for
      // rest/gather, and on the destination dot while the whip is in flight.
      var activeDot = root.shownIndex
      if (root.bar === null) {
        var arriving = root.previewWater === "lash" || root.previewWater === "wrap" || root.previewWater === "splash"
        activeDot = arriving ? root.previewTargetIndex : root.previewSourceIndex
      }
      for (var i = 0; i < root.ids.length; i++) {
        var c = root.centerOf(i)
        if (c < 0) continue
        var item = slots.itemAt(i)
        ctx.globalAlpha = item && (item.occupied || i === activeDot || root.attention[root.ids[i]]) ? 1 : 0.4
        if (i === activeDot) {
          ctx.globalAlpha = 1
          root.paintWaterTribe(ctx, c, cross, 1)
          continue
        }
        ctx.fillStyle = root.tint(i)
        ctx.beginPath()
        ctx.ellipse(spill + c - root.dotSize / 2, cross - root.dotSize / 2, root.dotSize, root.dotSize)
        ctx.fill()
      }
      ctx.globalAlpha = 1

      // The water bends from the old dot to the one you are on.
      root.paintWater(ctx, cross)
    }
  }

  Connections {
    target: root
    function onFgChanged() { canvas.requestPaint() }
    function onAccentTintChanged() { canvas.requestPaint() }
  }

  Grid {
    id: row
    columns: root.vertical ? 1 : Math.max(1, root.ids.length)

    Repeater {
      id: slots
      model: root.ids

      Item {
        required property int modelData
        required property int index

        readonly property var workspace: root.workspaceById(modelData)
        readonly property bool occupied: workspace !== null && workspace.toplevels.values.length > 0
        readonly property bool shown: index === root.shownIndex

        width: root.vertical ? root.barSize : root.slotSize
        height: root.vertical ? root.slotSize : root.barSize
        onOccupiedChanged: canvas.requestPaint()
        onXChanged: Qt.callLater(root.rowMoved)
        onYChanged: Qt.callLater(root.rowMoved)

        MouseArea {
          anchors.fill: parent
          cursorShape: Qt.PointingHandCursor
          onClicked: {
            if (parent.shown) root.cycleLayout()
            else root.focusWorkspace(parent.modelData)
          }
          onWheel: function(wheel) { root.scrollWorkspaces(wheel.angleDelta.y) }
        }
      }
    }
  }
}
