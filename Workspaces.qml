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
    Qt.callLater(root.bikeSync)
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

  // ------------------------------------------------------------ liquid view
  //
  // Each workspace is a dot. The shown one is a pill of liquid: switching
  // shoots a droplet at the new workspace on a thin neck, the rest of the
  // pill drains along the neck into it, and it lands with a wobble and a
  // splash that rains down over the desktop.

  // The preview harness can start before the palette has a value; fall back to
  // the stock colors so the dots and the bike still draw.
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
  readonly property real pillLength: Math.round(root.slotSize * 0.78)
  readonly property real dotSize: Math.max(4, Math.round(root.thickness * 0.55))
  readonly property real trailingGap: root.vertical ? 0 : Style.spaceReal(1.5)

  // Room past the widget's edges for the splash and the bike.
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

  // ---- liquid state, along the row's axis
  property real fromPos: -1
  property real toPos: -1
  property color fromColor: root.fg
  property color toColor: root.fg
  property real t: 1
  property bool splashed: true
  property var drops: []

  NumberAnimation {
    id: flow
    target: root
    property: "t"
    from: 0
    to: 1
    duration: Style.duration(720)
  }

  function clamp01(v) { return Math.max(0, Math.min(1, v)) }
  function smooth(a, b, v) { var x = clamp01((v - a) / (b - a)); return x * x * (3 - 2 * x) }
  function easeOut(v) { return 1 - Math.pow(1 - v, 3) }
  function easeInOut(v) { return v < 0.5 ? 4 * v * v * v : 1 - Math.pow(-2 * v + 2, 3) / 2 }

  // Head (where the liquid is going) and tail (what is left behind).
  function shape(tt) {
    var d = root.toPos - root.fromPos
    var hp = root.easeOut(root.clamp01(tt / 0.38))
    var tp = root.easeInOut(root.clamp01((tt - 0.25) / 0.45))
    var H = root.thickness, L = root.pillLength
    var grow = root.smooth(0.45, 0.8, tt)
    var drain = root.smooth(0.25, 0.7, tt)
    var s = {
      head: root.fromPos + d * hp,
      tail: root.fromPos + d * tp,
      headLen: H * 0.75 + (L - H * 0.75) * grow,
      headThick: H * 0.75 + H * 0.25 * grow,
      tailLen: L + (H * 0.5 - L) * drain,
      tailThick: H + (H * 0.45 - H) * drain,
      neck: Math.max(0.75, H * 0.09),
      color: Qt.tint(root.fromColor, Qt.rgba(root.toColor.r, root.toColor.g, root.toColor.b, hp))
    }
    // Landing: squash and stretch that settles out.
    if (tt > 0.66) {
      var w = (tt - 0.66) / 0.34
      var squash = Math.sin(w * Math.PI * 2.5) * Math.pow(1 - w, 2) * 0.55
      s.headThick *= 1 + squash
      s.headLen *= 1 - squash * 0.5
    }
    return s
  }

  function splash(at, dir) {
    var next = root.drops.slice()
    var count = 14 + Math.floor(Math.random() * 6)
    for (var i = 0; i < count; i++) {
      // A few heavy blobs, the rest a spray of fine droplets.
      var big = Math.random() < 0.2
      var speed = big ? 0.6 + Math.random() * 0.4 : 0.4 + Math.random() * 0.9
      next.push({
        u: at + (Math.random() - 0.5) * root.pillLength * 0.8,
        v: (Math.random() - 0.5) * root.thickness * 0.5,
        vu: (Math.random() * 130 + 15) * speed * dir * (Math.random() < 0.35 ? -1 : 1),
        vv: (Math.random() < 0.3 ? -1 : 1) * (Math.random() * 160 + 40) * speed,
        r: big ? Math.random() * 2.5 + 3 : Math.random() * 1.8 + 1,
        decay: 0.48 + Math.random() * 0.32,
        life: 1
      })
    }
    root.drops = next
  }

  // The slots move as the row is laid out; the liquid and the bike both
  // measure their places from where the dots ended up.
  function rowMoved() {
    root.moveTo()
    root.bikeSync()
  }

  onShownIndexChanged: {
    Qt.callLater(root.rowMoved)
  }
  onIdsChanged: {
    Qt.callLater(root.rowMoved)
  }

  function moveTo() {
    var index = root.shownIndex
    var pos = root.centerOf(index)
    if (index < 0 || pos < 0) return
    if (root.toPos < 0 || Style.reduceMotion) {
      root.fromPos = root.toPos = pos
      root.fromColor = root.toColor = root.tint(index)
      root.t = 1
      canvas.requestPaint()
      return
    }
    if (Math.abs(pos - root.toPos) < 0.5) {
      root.toColor = root.tint(index)
      canvas.requestPaint()
      return
    }
    // Mid-flight, the liquid sets off again from wherever it got to.
    var s = root.shape(root.t)
    root.fromPos = root.t < 1 ? (s.head + s.tail) / 2 : root.toPos
    root.fromColor = root.t < 1 ? s.color : root.toColor
    root.toPos = pos
    root.toColor = root.tint(index)
    root.splashed = false
    flow.restart()
  }

  onTChanged: {
    if (!root.splashed && root.t >= 0.66) {
      root.splashed = true
      root.splash(root.toPos, root.toPos >= root.fromPos ? 1 : -1)
    }
  }

  // ---------------------------------------------------------------- the bike
  //
  // A little red Akira bike lives on the dot of the workspace you are on. It
  // pulls a wheelie and burns out on the back wheel, and when you change
  // workspace it tears across the row to the new dot, digs its front wheel in
  // and lays itself down. After a moment it gets back up.
  //
  // It is drawn in local pixels: the back wheel's contact point is the origin,
  // the nose points along +x, and +y goes down. The whole thing is scaled to
  // the bar, so it fits between the bar's edges at any size.

  readonly property bool bikeOn: root.setting("bike", true)
  readonly property color bikeRed: "#e21a2b"
  readonly property color bikeRedLight: "#ff5a4a"
  readonly property color bikeRedDark: "#8d0c1b"

  readonly property real bikeUnit: root.barSize / 26
  readonly property real bikeFrontX: 16.8
  // Middle of the bike along its length, so it can lie centred on a dot.
  readonly property real bikeMid: 9.25
  readonly property real bikeGround: root.thickness * 0.55 + 1

  // off | rise | rest | ride | crash | down | fade
  property string bikePhase: "off"
  property real bikeT: 0
  property real bikePhaseDur: 0
  property real bikeU: 0
  property real bikeFromU: 0
  property real bikeToU: 0
  property real bikeTilt: 0
  property real bikeFromTilt: 0
  property real bikeToTilt: 0
  property real bikeAlpha: 0
  property real bikeFromAlpha: 0
  property real bikeToAlpha: 0
  property real bikeScale: 1
  property real bikeFromScale: 1
  property real bikeToScale: 1
  property int bikeDir: 1
  // 1 is upright; ~0.5 is lying on its side on the ground.
  property real bikeSquash: 1
  property real bikeFromSquash: 1
  property real bikeToSquash: 1
  property real bikeSpin: 0
  property real bikeRev: 0
  property real bikeSway: 0
  property real bikeClock: 0
  property real bikePuffClock: 0
  property var bikePuffs: []
  property int bikeWorkspace: -1

  // `omarchy agent look plugin --set previewBike=wheelie|ride|crash` draws a
  // pose without a monitor or a running bar.
  property string previewBike: ""

  readonly property bool bikeAnimating: (root.bikePhase !== "off" && (root.bikePhase !== "rest" || root.bikeRev > 0.002))
    || root.bikePuffs.length > 0

  function bikeCross() {
    return (root.vertical ? row.width : row.height) / 2 + root.spill
  }

  function bikeEnter(phase, duration) {
    root.bikePhase = phase
    root.bikeT = 0
    root.bikeClock = 0
    root.bikePuffClock = 0
    root.bikePhaseDur = duration === undefined ? 0 : duration
  }

  function bikeFacing(index) {
    // Face the middle of the row, so the bike stays inside the widget.
    return index >= root.ids.length - 1 ? -1 : 1
  }

  function bikeSpawn(index) {
    var u = root.centerOf(index)
    if (u < 0) return
    root.bikeU = u
    root.bikeFromU = u
    root.bikeToU = u
    root.bikeDir = root.bikeFacing(index)
    root.bikeTilt = 0
    root.bikeFromTilt = 0
    root.bikeToTilt = 18
    root.bikeAlpha = 0
    root.bikeFromAlpha = 0
    root.bikeToAlpha = 1
    root.bikeScale = 0.62
    root.bikeFromScale = 0.62
    root.bikeToScale = 1
    root.bikeSquash = 1
    root.bikeFromSquash = 1
    root.bikeToSquash = 1
    root.bikeSpin = 0
    root.bikeRev = 0
    root.bikeSway = 0
    root.bikePuffs = []
    root.bikeEnter("rise", Style.duration(300))
  }

  function bikePlace(index) {
    var u = root.centerOf(index)
    if (u < 0) return
    root.bikeU = u
    root.bikeFromU = u
    root.bikeToU = u
    root.bikeDir = root.bikeFacing(index)
    root.bikeTilt = 18
    root.bikeAlpha = 1
    root.bikeScale = 1
    root.bikeSquash = 1
    canvas.requestPaint()
  }

  function bikeSync() {
    if (!root.bikeOn || Style.reduceMotion) {
      root.bikePhase = "off"
      canvas.requestPaint()
      return
    }
    var index = root.shownIndex
    if (index < 0) return
    var id = root.activeWorkspaceId()

    if (root.bikePhase === "off") {
      root.bikeWorkspace = id
      root.bikeSpawn(index)
      return
    }
    if (id === root.bikeWorkspace) {
      // The same workspace: only the row under the bike may have moved.
      if (root.bikePhase === "rest") root.bikePlace(index)
      return
    }
    root.bikeWorkspace = id
    root.bikeGo(index)
  }

  function bikeGo(index) {
    var u = root.centerOf(index)
    if (u < 0) return
    var dir = u >= root.bikeU ? 1 : -1
    root.bikeDir = dir
    root.bikeFromU = root.bikeU
    // The nose reaches the dot, then it slides on and lies across it.
    root.bikeToU = u - dir * root.bikeFrontX
    // If it is cut short mid-crash, pick itself up before it sets off again.
    root.bikeFromTilt = Math.max(root.bikeTilt, 4)
    root.bikeToTilt = 6
    root.bikeFromAlpha = root.bikeAlpha
    root.bikeToAlpha = 1
    root.bikeFromScale = root.bikeScale
    root.bikeToScale = 1
    root.bikeFromSquash = root.bikeSquash
    root.bikeToSquash = 1
    var distance = Math.abs(root.bikeToU - root.bikeFromU)
    root.bikeEnter("ride", Style.duration(190 + Math.min(190, distance * 1.15)))
  }

  function bikePuff(strength, atFront) {
    var dir = root.bikeDir
    var u = root.bikeU + (atFront ? dir * root.bikeFrontX : 0)
    var v = root.bikeCross() + root.bikeGround - 1
    var next = root.bikePuffs.slice()
    var count = Math.random() < 0.45 ? 2 : 1
    for (var i = 0; i < count; i++) {
      next.push({
        kind: "smoke",
        u: u - dir * (1 + Math.random() * 2.5),
        v: v - Math.random() * 1.5,
        vu: -dir * (5 + Math.random() * 16) * strength,
        vv: -(3 + Math.random() * 8) * strength,
        g: -3,
        r: (1.1 + Math.random() * 1.4) * (0.7 + strength * 0.5),
        life: 1,
        decay: 0.45 + Math.random() * 0.4
      })
    }
    root.bikePuffs = next
  }

  function bikeCrashBurst() {
    var dir = root.bikeDir
    // At the moment it goes over, the middle of the bike is over the dot.
    var u = root.bikeU + dir * root.bikeMid
    var v = root.bikeCross() + root.bikeGround
    var next = root.bikePuffs.slice()
    for (var i = 0; i < 10; i++) {
      next.push({
        kind: "spark",
        u: u + (Math.random() - 0.5) * 12,
        v: v - Math.random() * 2,
        vu: -dir * (10 + Math.random() * 40),
        vv: -(20 + Math.random() * 50),
        g: 260,
        life: 1,
        decay: 0.25 + Math.random() * 0.2,
        hot: Math.random() < 0.4
      })
    }
    for (var j = 0; j < 6; j++) {
      next.push({
        kind: "smoke",
        u: u + (Math.random() - 0.5) * 14,
        v: v - Math.random() * 2,
        vu: -dir * (4 + Math.random() * 10),
        vv: -(6 + Math.random() * 12),
        g: -2,
        r: 1.6 + Math.random() * 1.6,
        life: 1,
        decay: 0.6 + Math.random() * 0.4
      })
    }
    root.bikePuffs = next
  }

  function bikeStepPuffs(dt) {
    if (root.bikePuffs.length === 0) return
    var next = []
    for (var i = 0; i < root.bikePuffs.length; i++) {
      var p = root.bikePuffs[i]
      p.u += p.vu * dt
      p.v += p.vv * dt
      p.vv += p.g * dt
      p.vu *= Math.pow(0.25, dt)
      p.vv *= Math.pow(0.7, dt)
      p.life -= dt / p.decay
      if (p.life > 0) next.push(p)
    }
    root.bikePuffs = next
  }

  function bikeTick(dt) {
    if (root.bikePhase === "off" && root.bikePuffs.length === 0) return
    root.bikeClock += dt
    root.bikeStepPuffs(dt)

    if (root.bikePhase === "off") return

    if (root.bikePhase === "rest") {
      if (root.bikeRev > 0.002) {
        root.bikeRev = Math.max(0, root.bikeRev - dt / 0.85)
        root.bikeSpin = (root.bikeSpin + (4 + root.bikeRev * 38) * dt) % (Math.PI * 2)
        root.bikeSway = Math.sin(root.bikeClock * 2.6) * 2.6 * Math.min(1, root.bikeRev * 1.5)
        root.bikeTilt = 18 + root.bikeSway
        root.bikePuffClock += dt
        if (root.bikePuffClock >= 0.1) {
          root.bikePuffClock = 0
          root.bikePuff(0.5 + root.bikeRev * 0.5, false)
        }
        if (root.bikeRev <= 0.002) {
          root.bikeRev = 0
          root.bikeSway = 0
          root.bikeTilt = 18
        }
      }
      return
    }

    root.bikeT = Math.min(1, root.bikeT + dt * 1000 / Math.max(1, root.bikePhaseDur))
    var t = root.bikeT

    if (root.bikePhase === "rise") {
      var rise = root.easeOut(t)
      root.bikeScale = root.bikeFromScale + (root.bikeToScale - root.bikeFromScale) * rise
      root.bikeTilt = root.bikeFromTilt + (root.bikeToTilt - root.bikeFromTilt) * rise
      root.bikeAlpha = root.bikeFromAlpha + (root.bikeToAlpha - root.bikeFromAlpha) * Math.min(1, t * 2.4)
      root.bikeSpin = (root.bikeSpin + (8 + 22 * rise) * dt) % (Math.PI * 2)
      root.bikePuffClock += dt
      if (t > 0.4 && root.bikePuffClock >= 0.1) {
        root.bikePuffClock = 0
        root.bikePuff(0.5, false)
      }
      if (t >= 1) {
        root.bikeTilt = 18
        root.bikeAlpha = 1
        root.bikeScale = 1
        root.bikeSquash = 1
        root.bikeEnter("rest")
        root.bikeRev = 0.85
        root.bikeClock = 0
      }
    } else if (root.bikePhase === "ride") {
      var glide = root.easeInOut(t)
      root.bikeU = root.bikeFromU + (root.bikeToU - root.bikeFromU) * glide
      root.bikeTilt = root.bikeFromTilt + (root.bikeToTilt - root.bikeFromTilt) * root.smooth(0, 0.55, t)
      root.bikeAlpha = root.bikeFromAlpha + (root.bikeToAlpha - root.bikeFromAlpha) * Math.min(1, t * 4)
      root.bikeScale = root.bikeFromScale + (root.bikeToScale - root.bikeFromScale) * Math.min(1, t * 4)
      root.bikeSquash = root.bikeFromSquash + (root.bikeToSquash - root.bikeFromSquash) * Math.min(1, t * 4)
      root.bikeSpin = (root.bikeSpin + 52 * dt) % (Math.PI * 2)
      root.bikePuffClock += dt
      if (root.bikePuffClock >= 0.05) {
        root.bikePuffClock = 0
        root.bikePuff(0.55, false)
      }
      if (t >= 1) {
        // Arrived: it slides the rest of the way in and tips over onto its side,
        // ending flat across the dot.
        root.bikeFromU = root.bikeToU
        root.bikeToU = root.bikeToU + root.bikeDir * (root.bikeFrontX - root.bikeMid)
        root.bikeFromTilt = root.bikeTilt
        root.bikeToTilt = -11
        root.bikeFromSquash = root.bikeSquash
        root.bikeToSquash = 0.5
        root.bikeEnter("crash", Style.duration(260))
        root.bikeCrashBurst()
      }
    } else if (root.bikePhase === "crash") {
      var fall = root.easeOut(t)
      root.bikeU = root.bikeFromU + (root.bikeToU - root.bikeFromU) * fall
      root.bikeTilt = root.bikeFromTilt + (root.bikeToTilt - root.bikeFromTilt) * fall
      root.bikeSquash = root.bikeFromSquash + (root.bikeToSquash - root.bikeFromSquash) * fall
      if (t > 0.75) {
        var settle = Math.sin((t - 0.75) / 0.25 * Math.PI)
        root.bikeTilt += settle * 2.5
        root.bikeSquash += settle * 0.03
      }
      if (t >= 1) root.bikeEnter("down", Style.duration(900))
    } else if (root.bikePhase === "down") {
      var wobble = Math.sin(root.bikeClock * 8) * Math.max(0, 1 - root.bikeClock * 2.5)
      root.bikeTilt = -11 + wobble * 1.4
      root.bikeSquash = 0.5 + wobble * 0.02
      root.bikePuffClock += dt
      if (root.bikePuffClock >= 0.55) {
        root.bikePuffClock = 0
        root.bikePuff(0.3, false)
      }
      if (t >= 1) root.bikeEnter("fade", Style.duration(200))
    } else if (root.bikePhase === "fade") {
      root.bikeAlpha = root.bikeFromAlpha * (1 - root.easeInOut(t))
      if (t >= 1) {
        root.bikePhase = "off"
        root.bikeAlpha = 0
        Qt.callLater(root.bikeSync)
      }
    }
  }

  function paintBike(ctx, cross) {
    var preview = root.previewBike !== ""
    if (!preview && (!root.bikeOn || root.bikePhase === "off" || root.bikeAlpha < 0.02)) return

    var state
    if (preview) {
      var pu = root.centerOf(Math.floor(root.ids.length / 2))
      if (pu < 0) pu = (root.vertical ? row.width : row.height) / 2
      var flat = root.previewBike === "crash"
      state = {
        // Lying down, the bike rests centred on the dot.
        u: pu - (flat ? root.bikeMid : 0),
        tilt: flat ? -11 : (root.previewBike === "ride" ? 6 : 18),
        squash: flat ? 0.5 : 1,
        alpha: 1,
        dir: 1,
        spin: 0.7,
        scale: 1
      }
    } else {
      state = {
        u: root.bikeU,
        tilt: root.bikeTilt,
        squash: root.bikeSquash,
        alpha: root.bikeAlpha,
        dir: root.bikeDir,
        spin: root.bikeSpin,
        scale: root.bikeScale
      }
    }

    var bs = root.bikeUnit * state.scale
    var ground = cross + root.bikeGround
    var x = root.spill + state.u

    // Smoke and sparks behind the bike.
    for (var i = 0; i < root.bikePuffs.length; i++) {
      var p = root.bikePuffs[i]
      var life = Math.max(0, p.life)
      if (p.kind === "spark") {
        ctx.globalAlpha = life * 0.9
        ctx.fillStyle = p.hot ? "#ffd27a" : "#ff6a3d"
        ctx.beginPath()
        ctx.ellipse(root.spill + p.u - 0.6, p.v - 0.6, 1.2, 1.2)
        ctx.fill()
      } else {
        var pr = p.r * (1.7 - life * 0.7)
        var smoke = ctx.createRadialGradient(root.spill + p.u, p.v, 0, root.spill + p.u, p.v, pr)
        smoke.addColorStop(0, Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.22 * life))
        smoke.addColorStop(1, Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0))
        ctx.globalAlpha = 1
        ctx.fillStyle = smoke
        ctx.beginPath()
        ctx.ellipse(root.spill + p.u - pr, p.v - pr, pr * 2, pr * 2)
        ctx.fill()
      }
    }
    ctx.globalAlpha = 1

    // A warm halo so the red reads against a dark bar.
    var centre = x + state.dir * root.bikeMid * bs
    var haloY = ground - 4 * bs * state.squash
    var halo = ctx.createRadialGradient(centre, haloY, 0, centre, haloY, 10 * bs)
    halo.addColorStop(0, Qt.rgba(root.bikeRed.r, root.bikeRed.g, root.bikeRed.b, 0.26 * state.alpha))
    halo.addColorStop(1, Qt.rgba(root.bikeRed.r, root.bikeRed.g, root.bikeRed.b, 0))
    ctx.fillStyle = halo
    ctx.beginPath()
    ctx.ellipse(centre - 10 * bs, haloY - 10 * bs, 20 * bs, 20 * bs)
    ctx.fill()

    // Speed streaks while it zooms.
    if (!preview && root.bikePhase === "ride") {
      var streak = Math.sin(root.bikeT * Math.PI)
      ctx.strokeStyle = Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.22 * streak)
      ctx.lineWidth = 0.8
      for (var s = 0; s < 3; s++) {
        var sy = ground - (2.5 + s * 2.6) * bs
        ctx.beginPath()
        ctx.moveTo(x - state.dir * (6 + s * 4) * bs, sy)
        ctx.lineTo(x - state.dir * (13 + s * 5) * bs, sy)
        ctx.stroke()
      }
    }

    ctx.save()
    ctx.globalAlpha = state.alpha
    ctx.translate(x, ground)
    ctx.scale(bs * state.dir, bs * state.squash)
    ctx.rotate(-state.tilt * Math.PI / 180)
    root.drawBike(ctx, state.spin)
    ctx.restore()
    ctx.globalAlpha = 1
  }

  function drawBikeWheel(ctx, cx, cy, r, spin) {
    ctx.save()
    ctx.translate(cx, cy)
    ctx.fillStyle = "#0b0a12"
    ctx.beginPath()
    ctx.arc(0, 0, r, 0, Math.PI * 2)
    ctx.fill()

    ctx.strokeStyle = "#4a4260"
    ctx.lineWidth = 0.5
    ctx.beginPath()
    ctx.arc(0, 0, r - 0.45, 0, Math.PI * 2)
    ctx.stroke()

    ctx.rotate(spin)
    ctx.strokeStyle = "#a79cc4"
    ctx.lineWidth = 0.45
    for (var i = 0; i < 3; i++) {
      var a = i * Math.PI * 2 / 3
      ctx.beginPath()
      ctx.moveTo(0, 0)
      ctx.lineTo(Math.cos(a) * (r - 0.9), Math.sin(a) * (r - 0.9))
      ctx.stroke()
    }

    ctx.fillStyle = root.bikeRed
    ctx.beginPath()
    ctx.arc(0, 0, 0.75, 0, Math.PI * 2)
    ctx.fill()
    ctx.restore()
  }

  function drawBike(ctx, spin) {
    root.drawBikeWheel(ctx, 0, -3.0, 3.0, spin)
    root.drawBikeWheel(ctx, root.bikeFrontX, -2.7, 2.7, spin * 1.15)

    // Swingarm and fork.
    ctx.strokeStyle = "#241d33"
    ctx.lineWidth = 1.1
    ctx.lineCap = "round"
    ctx.beginPath()
    ctx.moveTo(0.2, -3.2)
    ctx.lineTo(4.6, -5.0)
    ctx.moveTo(root.bikeFrontX, -2.9)
    ctx.lineTo(root.bikeFrontX - 1.7, -5.6)
    ctx.stroke()

    // Red fairing: pointed tail, seat hump, long low nose.
    ctx.fillStyle = root.bikeRed
    ctx.beginPath()
    ctx.moveTo(-1.4, -5.0)
    ctx.quadraticCurveTo(0.2, -7.0, 4.6, -8.7)
    ctx.quadraticCurveTo(7.2, -9.4, 8.9, -8.1)
    ctx.quadraticCurveTo(12.4, -7.2, 15.4, -6.6)
    ctx.quadraticCurveTo(18.0, -6.1, 19.5, -4.9)
    ctx.lineTo(19.9, -4.2)
    ctx.quadraticCurveTo(17.2, -4.6, 14.0, -4.6)
    ctx.quadraticCurveTo(9.4, -4.4, 6.0, -4.0)
    ctx.quadraticCurveTo(2.0, -3.8, -0.6, -4.4)
    ctx.closePath()
    ctx.fill()

    // Light along the tank.
    ctx.strokeStyle = root.bikeRedLight
    ctx.lineWidth = 0.55
    ctx.beginPath()
    ctx.moveTo(0.2, -6.4)
    ctx.quadraticCurveTo(4.6, -8.2, 8.6, -7.8)
    ctx.quadraticCurveTo(12.0, -7.0, 15.6, -6.2)
    ctx.stroke()

    // Dark underbelly.
    ctx.fillStyle = root.bikeRedDark
    ctx.beginPath()
    ctx.moveTo(4.6, -4.3)
    ctx.quadraticCurveTo(9.0, -4.8, 13.8, -4.9)
    ctx.quadraticCurveTo(12.0, -3.6, 8.4, -3.5)
    ctx.quadraticCurveTo(6.2, -3.6, 4.6, -4.3)
    ctx.closePath()
    ctx.fill()

    // Seat.
    ctx.fillStyle = "#191423"
    ctx.beginPath()
    ctx.moveTo(2.6, -8.3)
    ctx.quadraticCurveTo(4.8, -9.2, 7.4, -8.8)
    ctx.quadraticCurveTo(7.6, -8.0, 7.0, -7.6)
    ctx.quadraticCurveTo(4.6, -7.9, 2.8, -7.4)
    ctx.closePath()
    ctx.fill()

    // Windscreen.
    ctx.fillStyle = "rgba(150,240,255,0.35)"
    ctx.beginPath()
    ctx.moveTo(14.4, -7.0)
    ctx.quadraticCurveTo(16.6, -6.6, 17.8, -5.6)
    ctx.lineTo(16.4, -5.9)
    ctx.closePath()
    ctx.fill()

    // Headlight, with a little bloom.
    var beam = ctx.createRadialGradient(19.4, -5.0, 0, 19.4, -5.0, 2.4)
    beam.addColorStop(0, "rgba(220,250,255,0.55)")
    beam.addColorStop(1, "rgba(220,250,255,0)")
    ctx.fillStyle = beam
    ctx.beginPath()
    ctx.arc(19.4, -5.0, 2.4, 0, Math.PI * 2)
    ctx.fill()
    ctx.fillStyle = "#eafcff"
    ctx.beginPath()
    ctx.arc(19.2, -5.0, 0.85, 0, Math.PI * 2)
    ctx.fill()

    // Rider, hunched over the tank, with a rim light so the suit reads on a
    // dark bar.
    ctx.strokeStyle = "#6b5c94"
    ctx.lineWidth = 2.7
    ctx.beginPath()
    ctx.moveTo(5.0, -8.6)
    ctx.quadraticCurveTo(6.6, -10.6, 9.0, -10.8)
    ctx.stroke()

    ctx.strokeStyle = "#241d33"
    ctx.lineWidth = 2.0
    ctx.beginPath()
    ctx.moveTo(5.0, -8.6)
    ctx.quadraticCurveTo(6.6, -10.6, 9.0, -10.8)
    ctx.stroke()

    ctx.lineWidth = 1.2
    ctx.beginPath()
    ctx.moveTo(9.0, -10.6)
    ctx.lineTo(13.2, -8.6)
    ctx.stroke()

    ctx.beginPath()
    ctx.moveTo(5.2, -8.4)
    ctx.lineTo(7.4, -6.6)
    ctx.lineTo(6.6, -5.2)
    ctx.stroke()

    // Helmet and visor.
    ctx.fillStyle = "#2e2542"
    ctx.beginPath()
    ctx.arc(9.9, -11.2, 1.5, 0, Math.PI * 2)
    ctx.fill()
    ctx.strokeStyle = "#6b5c94"
    ctx.lineWidth = 0.45
    ctx.beginPath()
    ctx.arc(9.9, -11.2, 1.5, Math.PI * 0.85, Math.PI * 1.75)
    ctx.stroke()
    ctx.strokeStyle = "#8af8ff"
    ctx.lineWidth = 0.5
    ctx.beginPath()
    ctx.arc(9.9, -11.2, 1.05, -0.5, 0.7)
    ctx.stroke()
  }

  FrameAnimation {
    running: flow.running || root.drops.length > 0 || root.bikeAnimating
    onTriggered: {
      var dt = Math.min(0.05, frameTime)
      if (root.drops.length > 0) {
        var next = []
        for (var i = 0; i < root.drops.length; i++) {
          var p = root.drops[i]
          p.u += p.vu * dt
          p.v += p.vv * dt
          p.vv += 520 * dt
          p.vu *= Math.pow(0.6, dt)
          p.life -= dt / p.decay
          if (p.life > 0) next.push(p)
        }
        root.drops = next
      }
      root.bikeTick(dt)
      canvas.requestPaint()
      if (splashWindow.visible) splashCanvas.requestPaint()
    }
  }

  // Now and then the bike blips the throttle and smokes the back tyre again,
  // so it is alive while you sit on the same workspace.
  Timer {
    id: bikeRevTimer
    interval: 5200
    repeat: true
    running: root.bikePhase === "rest" && root.bikeOn && !Style.reduceMotion
    onTriggered: {
      root.bikeRev = 1
      root.bikeClock = 0
      root.bikePuffClock = 0
    }
  }

  // ---- splash past the bar
  //
  // The bar's surface is only as thick as the bar, so drops that leave it are
  // drawn on a click-through layer over the whole screen. The bar draws the part
  // of a drop inside its strip and this layer the part outside, so it is
  // seamless whichever surface the compositor stacks on top.

  readonly property var barWindow: root.QsWindow.window
  readonly property string edge: root.bar && root.bar.position ? root.bar.position : (root.vertical ? "left" : "top")

  PanelWindow {
    id: splashWindow
    screen: root.barWindow ? root.barWindow.screen : null
    visible: !!root.barWindow && !root.underFullscreen && !(root.bar && root.bar.barHidden)
      && (flow.running || root.drops.length > 0)
    color: "transparent"
    surfaceFormat.opaque: false
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.namespace: "omarchy-workspaces-splash"
    WlrLayershell.layer: WlrLayer.Top
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    mask: Region {}

    anchors { top: true; bottom: true; left: true; right: true }

    Canvas {
      id: splashCanvas
      anchors.fill: parent
      renderStrategy: Canvas.Cooperative

      onPaint: {
        var ctx = getContext("2d")
        ctx.reset()
        ctx.clearRect(0, 0, width, height)
        if (root.drops.length === 0 || !root.barWindow) return

        // Only outside the bar's strip; the bar draws inside it.
        var bw = root.barWindow.width, bh = root.barWindow.height
        ctx.beginPath()
        if (root.edge === "bottom") ctx.rect(0, 0, width, height - bh)
        else if (root.edge === "left") ctx.rect(bw, 0, width - bw, height)
        else if (root.edge === "right") ctx.rect(0, 0, width - bw, height)
        else ctx.rect(0, bh, width, height - bh)
        ctx.clip()

        // Line up with the widget's canvas, as it sits in the bar's surface.
        var o = canvas.mapToItem(null, 0, 0)
        var ox = o.x + (root.edge === "right" ? width - bw : 0)
        var oy = o.y + (root.edge === "bottom" ? height - bh : 0)
        ctx.translate(ox, oy)
        var spill = canvas.spill
        var cross = (root.vertical ? row.width : row.height) / 2 + spill
        if (root.vertical) {
          ctx.translate(canvas.width, 0)
          ctx.rotate(Math.PI / 2)
        }

        var s = root.shape(root.t)
        ctx.fillStyle = s.color
        for (var j = 0; j < root.drops.length; j++) {
          var p = root.drops[j]
          ctx.globalAlpha = Math.max(0, p.life)
          ctx.beginPath()
          ctx.ellipse(spill + p.u - p.r, cross + p.v - p.r, p.r * 2, p.r * 2)
          ctx.fill()
        }
      }
    }
  }

  implicitWidth: (root.vertical ? root.barSize : row.implicitWidth) + trailingGap
  implicitHeight: root.vertical ? row.implicitHeight : root.barSize

  Canvas {
    id: canvas
    // Room past the widget's edges for the splash and the bike.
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
      function capsule(c, len, thick) {
        if (len <= thick) {
          ctx.ellipse(spill + c - len / 2, cross - thick / 2, len, thick)
        } else {
          ctx.roundedRect(spill + c - len / 2, cross - thick / 2, len, thick, thick / 2, thick / 2)
        }
      }

      // Glow behind workspaces that want attention, breathing with pulse.
      for (var g = 0; g < root.ids.length; g++) {
        var kind = root.attention[root.ids[g]]
        if (!kind) continue
        var gc = root.centerOf(g)
        if (gc < 0) continue
        var col = kind === "alert" ? Color.urgent : root.tint(g)
        var reach = (g === root.shownIndex ? root.pillLength / 2 : root.dotSize / 2) + root.thickness * (0.7 + 0.35 * root.pulse)
        var grad = ctx.createRadialGradient(spill + gc, cross, 0, spill + gc, cross, reach)
        grad.addColorStop(0, Qt.rgba(col.r, col.g, col.b, 0.85))
        grad.addColorStop(0.45, Qt.rgba(col.r, col.g, col.b, 0.35 + 0.25 * root.pulse))
        grad.addColorStop(1, Qt.rgba(col.r, col.g, col.b, 0))
        ctx.fillStyle = grad
        ctx.beginPath()
        ctx.ellipse(spill + gc - reach, cross - reach, reach * 2, reach * 2)
        ctx.fill()
      }

      // Dots
      for (var i = 0; i < root.ids.length; i++) {
        var c = root.centerOf(i)
        if (c < 0) continue
        var item = slots.itemAt(i)
        ctx.globalAlpha = item && (item.occupied || i === root.shownIndex || root.attention[root.ids[i]]) ? 1 : 0.4
        ctx.fillStyle = root.tint(i)
        ctx.beginPath()
        ctx.ellipse(spill + c - root.dotSize / 2, cross - root.dotSize / 2, root.dotSize, root.dotSize)
        ctx.fill()
      }
      ctx.globalAlpha = 1
      if (root.toPos < 0) return

      var s = root.shape(root.t)
      ctx.fillStyle = s.color

      // Neck between tail and head, pinched in the middle.
      var gap = Math.abs(s.head - s.tail)
      if (root.t < 1 && gap > 1 && root.t < 0.7) {
        var a = Math.min(s.head, s.tail), b = Math.max(s.head, s.tail)
        var headFirst = s.head < s.tail
        var ha = (headFirst ? s.headThick : s.tailThick) / 2 * 0.9
        var hb = (headFirst ? s.tailThick : s.headThick) / 2 * 0.9
        var n = s.neck
        // Pinch off each cap over k, then a thin strand between them.
        var A = spill + a + (headFirst ? s.headLen : s.tailLen) / 2 * 0.55
        var B = spill + b - (headFirst ? s.tailLen : s.headLen) / 2 * 0.55
        var k = Math.max(0.5, Math.min((B - A) / 2, root.thickness * 0.8))
        ctx.beginPath()
        ctx.moveTo(A, cross - ha)
        ctx.bezierCurveTo(A + k * 0.5, cross - ha, A + k * 0.5, cross - n, A + k, cross - n)
        ctx.lineTo(B - k, cross - n)
        ctx.bezierCurveTo(B - k * 0.5, cross - n, B - k * 0.5, cross - hb, B, cross - hb)
        ctx.lineTo(B, cross + hb)
        ctx.bezierCurveTo(B - k * 0.5, cross + hb, B - k * 0.5, cross + n, B - k, cross + n)
        ctx.lineTo(A + k, cross + n)
        ctx.bezierCurveTo(A + k * 0.5, cross + n, A + k * 0.5, cross + ha, A, cross + ha)
        ctx.closePath()
        ctx.fill()
      }

      if (root.t < 0.7) {
        ctx.beginPath()
        capsule(s.tail, s.tailLen, s.tailThick)
        ctx.fill()
      }
      ctx.beginPath()
      capsule(s.head, s.headLen, s.headThick)
      ctx.fill()

      // The bike rides on the dot you are on.
      root.paintBike(ctx, cross)

      // Splash
      for (var j = 0; j < root.drops.length; j++) {
        var p = root.drops[j]
        ctx.globalAlpha = Math.max(0, p.life)
        ctx.beginPath()
        ctx.ellipse(spill + p.u - p.r, cross + p.v - p.r, p.r * 2, p.r * 2)
        ctx.fill()
      }
      ctx.globalAlpha = 1
    }
  }

  Connections {
    target: root
    function onFgChanged() { root.moveTo(); canvas.requestPaint() }
  }
  Connections {
    target: Color
    function onAccentChanged() { root.toColor = root.tint(root.shownIndex); canvas.requestPaint() }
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
