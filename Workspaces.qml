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

  // ------------------------------------------------------------ workspace dots
  //
  // Each workspace is a dot, coloured from the bar's text color at the first
  // to the accent at the last. The bike sits on the one you are on.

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
  readonly property real dotSize: Math.max(4, Math.round(root.thickness * 0.55))
  readonly property real trailingGap: root.vertical ? 0 : Style.spaceReal(1.5)

  // Room past the widget's edges for the bike.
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

  // Easing shared by the bike animation.
  function clamp01(v) { return Math.max(0, Math.min(1, v)) }
  function smooth(a, b, v) { var x = clamp01((v - a) / (b - a)); return x * x * (3 - 2 * x) }
  function easeOut(v) { return 1 - Math.pow(1 - v, 3) }
  function easeInOut(v) { return v < 0.5 ? 4 * v * v * v : 1 - Math.pow(-2 * v + 2, 3) / 2 }

  // The slots move as the row is laid out; the bike measures its place from
  // where the dots ended up.
  function rowMoved() {
    root.bikeSync()
    canvas.requestPaint()
  }

  onShownIndexChanged: {
    Qt.callLater(root.rowMoved)
  }
  onIdsChanged: {
    Qt.callLater(root.rowMoved)
  }

  // ---------------------------------------------------------------- the bike
  //
  // A little red Akira bike lives on the dot of the workspace you are on. It
  // sits level on the ground, pulls a wheelie and burns out right before it
  // tears across the row to the new dot, then settles level on the ground
  // again.
  //
  // It is drawn in local pixels: the back wheel's contact point is the origin,
  // the nose points along +x, and +y goes down. The whole thing is scaled to
  // the bar, so it fits between the bar's edges at any size.

  readonly property bool bikeOn: root.setting("bike", true)
  // Akira blood-red pod palette (model reference: Kaneda's Bike by Mike BlueG,
  // CC-BY 4.0; the silhouette is redrawn as vector Canvas paths, not shipped).
  readonly property color bikeRed: "#E15A3C"
  readonly property color bikeRedLight: "#FF7A55"
  readonly property color bikeRedDark: "#8A2E1F"
  readonly property color bikeBlack: "#0F0F0F"
  readonly property color bikePanel: "#1E1E1E"
  readonly property color bikeSilverHi: "#969696"
  readonly property color bikeSilver: "#787878"
  readonly property color bikeSilverLo: "#5A5A5A"
  readonly property color bikeGold: "#B4874B"
  readonly property color bikeTail: "#FF4A3A"

  readonly property real bikeUnit: root.barSize / 26
  readonly property real bikeFrontX: 16.8
  // Middle of the long, low pod along its length, so it centres on a dot.
  readonly property real bikeMid: 8.6
  readonly property real bikeGround: root.thickness * 0.55 + 1

  // off | rise | rest | wheelie | ride | arrive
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
  property real bikeSpin: 0
  property real bikeSpinF: 0
  property real bikeRev: 0
  property real bikeClock: 0
  property real bikePuffClock: 0
  property real bikeSparkClock: 0
  property real bikeSparkFClock: 0
  property var bikePuffs: []
  property int bikeWorkspace: -1

  // `omarchy agent look plugin --set previewBike=wheelie|ride|arrive` draws a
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
    root.bikeSparkClock = 0
    root.bikeSparkFClock = 0
    root.bikePhaseDur = duration === undefined ? 0 : duration
  }

  function bikeFacing(index) {
    // Face the middle of the row, so the bike stays inside the widget.
    return index >= root.ids.length - 1 ? -1 : 1
  }

  function bikeSpawn(index) {
    var u = root.centerOf(index)
    if (u < 0) return
    var dir = root.bikeFacing(index)
    root.bikeU = u - dir * root.bikeMid
    root.bikeFromU = root.bikeU
    root.bikeToU = root.bikeU
    root.bikeDir = dir
    root.bikeTilt = 0
    root.bikeFromTilt = 0
    root.bikeToTilt = 0
    root.bikeAlpha = 0
    root.bikeFromAlpha = 0
    root.bikeToAlpha = 1
    root.bikeScale = 0.62
    root.bikeFromScale = 0.62
    root.bikeToScale = 1
    root.bikeSpin = 0
    root.bikeSpinF = 0
    root.bikeRev = 0
    root.bikePuffs = []
    root.bikeEnter("rise", Style.duration(300))
  }

  function bikePlace(index) {
    var u = root.centerOf(index)
    if (u < 0) return
    var dir = root.bikeFacing(index)
    root.bikeU = u - dir * root.bikeMid
    root.bikeFromU = root.bikeU
    root.bikeToU = root.bikeU
    root.bikeDir = dir
    root.bikeTilt = 0
    root.bikeAlpha = 1
    root.bikeScale = 1
    root.bikeSpinF = root.bikeSpin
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
    // Pop a wheelie on the spot, then the front tyre comes down and it rides
    // centred on the new dot, level on the ground.
    root.bikeToU = u - dir * root.bikeMid
    root.bikeFromTilt = root.bikeTilt
    root.bikeToTilt = 33
    root.bikeFromAlpha = root.bikeAlpha
    root.bikeToAlpha = 1
    root.bikeFromScale = root.bikeScale
    root.bikeToScale = 1
    root.bikeEnter("wheelie", Style.duration(420))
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

  function bikePushParticle(p) {
    var next = root.bikePuffs.slice()
    next.push(p)
    if (next.length > 80) next = next.slice(next.length - 80)
    root.bikePuffs = next
  }

  // Akira's electric motor cracks green off the front wheel at speed.
  function bikeSparkFront(strength) {
    var dir = root.bikeDir
    var u = root.bikeU + dir * root.bikeFrontX
    var v = root.bikeCross() + root.bikeGround - 0.4
    var count = 1 + (Math.random() < 0.35 ? 1 : 0)
    for (var i = 0; i < count; i++) {
      root.bikePushParticle({
        kind: "spark",
        green: true,
        u: u + (Math.random() - 0.5) * 1.2,
        v: v - Math.random() * 1.6,
        vu: (Math.random() - 0.5) * 44 * (0.6 + strength * 0.4),
        vv: (Math.random() - 0.5) * 24 * (0.6 + strength * 0.4),
        g: 0,
        life: 1,
        decay: 0.07 + Math.random() * 0.05,
        hot: Math.random() < 0.35
      })
    }
  }

  // Friction sparks skitter rearward off the loaded rear tyre.
  function bikeSparkRear(strength) {
    var dir = root.bikeDir
    var u = root.bikeU
    var v = root.bikeCross() + root.bikeGround - 0.5
    var count = 1 + (Math.random() < 0.45 ? 1 : 0)
    for (var i = 0; i < count; i++) {
      root.bikePushParticle({
        kind: "spark",
        green: false,
        u: u + (Math.random() - 0.5) * 1.5,
        v: v - Math.random() * 0.6,
        vu: -dir * (18 + Math.random() * 38) * (0.5 + strength * 0.5),
        vv: -(4 + Math.random() * 20),
        g: 140,
        life: 1,
        decay: 0.07 + Math.random() * 0.05,
        hot: Math.random() < 0.4
      })
    }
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
        root.bikeSpin = (root.bikeSpin + (6 + root.bikeRev * 55) * dt) % (Math.PI * 2)
        // Idle burnout: the bike stays level and just shudders a little.
        root.bikeTilt = Math.sin(root.bikeClock * 30) * 0.7 * Math.min(1, root.bikeRev * 1.5)
        root.bikePuffClock += dt
        if (root.bikePuffClock >= 0.08) {
          root.bikePuffClock = 0
          root.bikePuff(0.5 + root.bikeRev * 0.5, false)
        }
        if (root.bikeRev > 0.25) {
          root.bikeSparkClock += dt
          if (root.bikeSparkClock >= 0.085) {
            root.bikeSparkClock = 0
            root.bikeSparkRear(0.7)
          }
        }
        if (root.bikeRev <= 0.002) {
          root.bikeRev = 0
          root.bikeTilt = 0
        }
      }
      return
    }

    root.bikeT = Math.min(1, root.bikeT + dt * 1000 / Math.max(1, root.bikePhaseDur))
    var t = root.bikeT

    if (root.bikePhase === "rise") {
      var rise = root.easeOut(t)
      root.bikeScale = root.bikeFromScale + (root.bikeToScale - root.bikeFromScale) * rise
      root.bikeTilt = 0
      root.bikeAlpha = root.bikeFromAlpha + (root.bikeToAlpha - root.bikeFromAlpha) * Math.min(1, t * 2.4)
      root.bikeSpin = (root.bikeSpin + (8 + 22 * rise) * dt) % (Math.PI * 2)
      root.bikeSpinF = (root.bikeSpinF + 6 * rise * dt) % (Math.PI * 2)
      root.bikePuffClock += dt
      if (t > 0.4 && root.bikePuffClock >= 0.1) {
        root.bikePuffClock = 0
        root.bikePuff(0.5, false)
      }
      root.bikeSparkFClock += dt
      if (t > 0.45 && root.bikeSparkFClock >= 0.1) {
        root.bikeSparkFClock = 0
        root.bikeSparkFront(0.55)
      }
      if (t >= 1) {
        root.bikeTilt = 0
        root.bikeAlpha = 1
        root.bikeScale = 1
        root.bikeEnter("rest")
      }
    } else if (root.bikePhase === "wheelie") {
      // Caused lift: a short rear squat pre-load, then an ease-out pop to 36°
      // with a little overshoot before settling at 33°.
      var pop
      if (t < 0.15) pop = -2 * (t / 0.15)
      else if (t < 0.85) pop = -2 + 38 * root.easeOut((t - 0.15) / 0.70)
      else pop = 36 - 3 * root.smooth(0, 1, (t - 0.85) / 0.15)
      root.bikeU = root.bikeFromU
      root.bikeTilt = pop
      root.bikeAlpha = root.bikeFromAlpha + (root.bikeToAlpha - root.bikeFromAlpha) * Math.min(1, t * 4)
      root.bikeScale = root.bikeFromScale + (root.bikeToScale - root.bikeFromScale) * Math.min(1, t * 4)
      root.bikeSpin = (root.bikeSpin + (24 + 66 * Math.max(0, (pop + 2) / 38)) * dt) % (Math.PI * 2)
      root.bikePuffClock += dt
      if (root.bikePuffClock >= 0.05) {
        root.bikePuffClock = 0
        root.bikePuff(0.85, false)
      }
      if (t > 0.15) {
        root.bikeSparkClock += dt
        if (root.bikeSparkClock >= 0.06) {
          root.bikeSparkClock = 0
          root.bikeSparkRear(0.85)
        }
        root.bikeSparkFClock += dt
        if (root.bikeSparkFClock >= 0.09) {
          root.bikeSparkFClock = 0
          root.bikeSparkFront(0.6)
        }
      }
      if (t >= 1) {
        var distance = Math.abs(root.bikeToU - root.bikeFromU)
        root.bikeFromTilt = root.bikeTilt
        root.bikeToTilt = 6
        root.bikeEnter("ride", Style.duration(190 + Math.min(190, distance * 1.15)))
      }
    } else if (root.bikePhase === "ride") {
      var glide = root.easeInOut(t)
      var prevU = root.bikeU
      root.bikeU = root.bikeFromU + (root.bikeToU - root.bikeFromU) * glide
      // Roll, don't moonwalk: wheel angle follows distance travelled.
      var travel = Math.abs(root.bikeU - prevU) / Math.max(0.01, root.bikeUnit * root.bikeScale)
      root.bikeSpin = (root.bikeSpin + travel / 2.73) % (Math.PI * 2)
      root.bikeSpinF = (root.bikeSpinF + travel / 2.64) % (Math.PI * 2)
      root.bikeTilt = root.bikeFromTilt + (root.bikeToTilt - root.bikeFromTilt) * root.smooth(0, 0.6, t)
      root.bikePuffClock += dt
      if (root.bikePuffClock >= 0.075) {
        root.bikePuffClock = 0
        root.bikePuff(0.45, false)
      }
      root.bikeSparkFClock += dt
      if (root.bikeSparkFClock >= 0.085) {
        root.bikeSparkFClock = 0
        root.bikeSparkFront(0.65)
      }
      if (t >= 1) {
        root.bikeU = root.bikeToU
        // Brake clunk: it dips slightly nose-down before rebounding level.
        root.bikeFromTilt = root.bikeTilt
        root.bikeToTilt = -2
        root.bikeEnter("arrive", Style.duration(260))
        root.bikeSparkRear(1.3)
        root.bikeSparkRear(0.9)
        root.bikePuff(0.55, false)
      }
    } else if (root.bikePhase === "arrive") {
      root.bikeU = root.bikeToU
      if (t < 0.4) {
        root.bikeTilt = root.bikeFromTilt + (root.bikeToTilt - root.bikeFromTilt) * root.easeOut(t / 0.4)
      } else {
        root.bikeTilt = root.bikeToTilt + (0 - root.bikeToTilt) * root.easeOut((t - 0.4) / 0.6)
      }
      if (t >= 1) {
        root.bikeTilt = 0
        root.bikeSpin = 0
        root.bikeSpinF = 0
        root.bikeEnter("rest")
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
      var pose = root.previewBike
      state = {
        u: pu - root.bikeMid,
        tilt: pose === "wheelie" ? 33 : (pose === "ride" ? 6 : 0),
        alpha: 1,
        dir: 1,
        spin: 0.7,
        spinF: 0.7,
        scale: 1
      }
    } else {
      state = {
        u: root.bikeU,
        tilt: root.bikeTilt,
        alpha: root.bikeAlpha,
        dir: root.bikeDir,
        spin: root.bikeSpin,
        spinF: root.bikeSpinF,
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
        // Green electric crackle off the front rim; orange friction off the
        // rear tyre.
        var sc = p.green ? (p.hot ? "#CFFF9A" : "#7CFF5A") : (p.hot ? "#FFD27A" : "#FF6A3D")
        ctx.globalAlpha = Math.min(1, life * 1.15)
        ctx.strokeStyle = sc
        ctx.lineWidth = 0.85
        ctx.lineCap = "round"
        ctx.beginPath()
        ctx.moveTo(root.spill + p.u, p.v)
        ctx.lineTo(root.spill + p.u - p.vu * 0.022, p.v - p.vv * 0.022)
        ctx.stroke()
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
    var haloY = ground - 4 * bs
    var halo = ctx.createRadialGradient(centre, haloY, 0, centre, haloY, 10 * bs)
    halo.addColorStop(0, Qt.rgba(root.bikeRed.r, root.bikeRed.g, root.bikeRed.b, 0.26 * state.alpha))
    halo.addColorStop(1, Qt.rgba(root.bikeRed.r, root.bikeRed.g, root.bikeRed.b, 0))
    ctx.fillStyle = halo
    ctx.beginPath()
    ctx.ellipse(centre - 10 * bs, haloY - 10 * bs, 20 * bs, 20 * bs)
    ctx.fill()

    // Akira-style long-exposure tail light: a hot red streak hanging off the
    // back of the bike while it pops the wheelie and tears down the row.
    if (!preview) {
      var trailPower = 0
      if (root.bikePhase === "wheelie") trailPower = root.smooth(0, 0.3, root.bikeT)
      else if (root.bikePhase === "ride") trailPower = 1
      else if (root.bikePhase === "arrive") trailPower = 1 - root.smooth(0, 0.55, root.bikeT)
      if (trailPower > 0.01) {
        // Follow the tail light through the wheelie tilt.
        var tailTh = state.tilt * Math.PI / 180
        var tailX = x + state.dir * (-2.45 * Math.cos(tailTh) - 4.9 * Math.sin(tailTh)) * bs
        var tailY = ground + (2.45 * Math.sin(tailTh) - 4.9 * Math.cos(tailTh)) * bs
        var trailLen = (12 + 15 * trailPower) * bs
        var trail = ctx.createLinearGradient(tailX, tailY, tailX - state.dir * trailLen, tailY)
        trail.addColorStop(0, Qt.rgba(root.bikeTail.r, root.bikeTail.g, root.bikeTail.b, 0.9 * trailPower * state.alpha))
        trail.addColorStop(0.38, Qt.rgba(root.bikeRed.r, root.bikeRed.g, root.bikeRed.b, 0.48 * trailPower * state.alpha))
        trail.addColorStop(1, Qt.rgba(root.bikeRed.r, root.bikeRed.g, root.bikeRed.b, 0))
        ctx.strokeStyle = trail
        ctx.lineWidth = 1.9 * bs
        ctx.lineCap = "round"
        ctx.beginPath()
        ctx.moveTo(tailX, tailY)
        ctx.lineTo(tailX - state.dir * trailLen, tailY)
        ctx.stroke()

        // A thin white-hot core close to the tail light.
        var core = ctx.createLinearGradient(tailX, tailY, tailX - state.dir * trailLen * 0.5, tailY)
        core.addColorStop(0, Qt.rgba(1, 0.92, 0.88, 0.75 * trailPower * state.alpha))
        core.addColorStop(1, Qt.rgba(1, 0.92, 0.88, 0))
        ctx.strokeStyle = core
        ctx.lineWidth = 0.65 * bs
        ctx.beginPath()
        ctx.moveTo(tailX, tailY)
        ctx.lineTo(tailX - state.dir * trailLen * 0.5, tailY)
        ctx.stroke()
      }
    }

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
    ctx.scale(bs * state.dir, bs)
    ctx.rotate(-state.tilt * Math.PI / 180)
    root.drawBike(ctx, state.spin, state.spinF, !preview && root.bikePhase === "ride")
    ctx.restore()
    ctx.globalAlpha = 1
  }

  function drawBikeWheel(ctx, cx, cy, r, spin, blur) {
    ctx.save()
    ctx.translate(cx, cy)

    // Wide slick tyre.
    ctx.fillStyle = root.bikeBlack
    ctx.beginPath()
    ctx.arc(0, 0, r, 0, Math.PI * 2)
    ctx.fill()
    ctx.strokeStyle = root.bikePanel
    ctx.lineWidth = 0.55
    ctx.beginPath()
    ctx.arc(0, 0, r - 0.34, 0, Math.PI * 2)
    ctx.stroke()

    // Silver rim and inner lip.
    ctx.strokeStyle = root.bikeSilver
    ctx.lineWidth = 0.5
    ctx.beginPath()
    ctx.arc(0, 0, r - 0.76, 0, Math.PI * 2)
    ctx.stroke()
    ctx.strokeStyle = root.bikeSilverLo
    ctx.lineWidth = 0.3
    ctx.beginPath()
    ctx.arc(0, 0, r - 1.08, 0, Math.PI * 2)
    ctx.stroke()

    if (blur) {
      // At speed the spokes blur to ghost arcs.
      ctx.strokeStyle = root.bikeSilverHi
      ctx.lineWidth = 0.34
      ctx.globalAlpha = 0.55
      for (var b = 0; b < 2; b++) {
        var a0 = spin * (b ? -0.7 : 0.7) + b * 1.7
        ctx.beginPath()
        ctx.arc(0, 0, r - 1.2, a0, a0 + 1.25)
        ctx.stroke()
      }
      ctx.globalAlpha = 1
    } else {
      ctx.save()
      ctx.rotate(spin)
      ctx.strokeStyle = root.bikeSilverHi
      ctx.lineWidth = 0.4
      ctx.lineCap = "round"
      for (var i = 0; i < 3; i++) {
        var a = i * Math.PI * 2 / 3
        ctx.beginPath()
        ctx.moveTo(Math.cos(a) * 0.78, Math.sin(a) * 0.78)
        ctx.lineTo(Math.cos(a) * (r - 1.15), Math.sin(a) * (r - 1.15))
        ctx.stroke()
      }
      ctx.restore()
    }

    // Gold hub.
    ctx.fillStyle = root.bikeGold
    ctx.beginPath()
    ctx.arc(0, 0, 0.78, 0, Math.PI * 2)
    ctx.fill()
    ctx.fillStyle = root.bikePanel
    ctx.beginPath()
    ctx.arc(0, 0, 0.3, 0, Math.PI * 2)
    ctx.fill()
    ctx.restore()
  }

  function drawBike(ctx, spin, spinF, blur) {
    // Full-length red monocoque fairing: pointed tail, low belly, long nose.
    ctx.fillStyle = root.bikeRed
    ctx.beginPath()
    ctx.moveTo(-2.65, -5.0)
    ctx.quadraticCurveTo(-1.6, -6.3, 0.3, -7.6)
    ctx.quadraticCurveTo(4.0, -8.6, 6.0, -8.65)
    ctx.quadraticCurveTo(9.5, -8.3, 11.0, -8.0)
    ctx.quadraticCurveTo(14.2, -7.4, 15.6, -6.9)
    ctx.quadraticCurveTo(18.3, -5.4, 19.44, -4.95)
    ctx.lineTo(18.4, -3.8)
    ctx.quadraticCurveTo(16.0, -1.4, 14.8, -1.5)
    ctx.quadraticCurveTo(11.0, -1.3, 9.0, -1.4)
    ctx.quadraticCurveTo(5.0, -1.4, 3.2, -1.6)
    ctx.quadraticCurveTo(0.4, -2.2, -0.8, -2.4)
    ctx.quadraticCurveTo(-2.0, -3.0, -2.65, -5.0)
    ctx.closePath()
    ctx.fill()

    // Pinstripe highlight along the tank crest.
    ctx.strokeStyle = root.bikeRedLight
    ctx.lineWidth = 0.5
    ctx.beginPath()
    ctx.moveTo(1.8, -7.75)
    ctx.quadraticCurveTo(5.5, -8.5, 9.5, -8.05)
    ctx.quadraticCurveTo(12.5, -7.6, 15.0, -6.85)
    ctx.stroke()

    // Pale windscreen / upper nose fairing (the signature white panel).
    ctx.fillStyle = Qt.rgba(0.93, 0.96, 1.0, 0.88)
    ctx.beginPath()
    ctx.moveTo(9.3, -8.08)
    ctx.quadraticCurveTo(13.8, -7.55, 17.2, -5.75)
    ctx.lineTo(15.0, -4.95)
    ctx.quadraticCurveTo(12.8, -6.25, 8.9, -6.95)
    ctx.closePath()
    ctx.fill()
    ctx.strokeStyle = "rgba(220,245,255,0.7)"
    ctx.lineWidth = 0.3
    ctx.beginPath()
    ctx.moveTo(9.2, -8.02)
    ctx.quadraticCurveTo(13.8, -7.5, 17.2, -5.75)
    ctx.stroke()

    // Dark underbelly sliver.
    ctx.fillStyle = root.bikeRedDark
    ctx.beginPath()
    ctx.moveTo(4.4, -2.5)
    ctx.quadraticCurveTo(8.8, -2.0, 14.6, -2.25)
    ctx.quadraticCurveTo(13.8, -1.55, 9.0, -1.45)
    ctx.quadraticCurveTo(5.4, -1.5, 4.4, -2.5)
    ctx.closePath()
    ctx.fill()

    // Side-panel seams.
    ctx.globalAlpha = 0.5
    ctx.strokeStyle = root.bikePanel
    ctx.lineWidth = 0.36
    ctx.beginPath()
    ctx.moveTo(14.7, -5.8)
    ctx.lineTo(12.6, -2.0)
    ctx.moveTo(4.4, -5.7)
    ctx.lineTo(3.2, -3.1)
    ctx.stroke()
    ctx.globalAlpha = 1

    // Exposed engine case tucked low.
    ctx.fillStyle = root.bikeSilverLo
    ctx.beginPath()
    ctx.arc(5.1, -3.15, 1.25, 0, Math.PI * 2)
    ctx.fill()
    ctx.strokeStyle = root.bikeSilverHi
    ctx.lineWidth = 0.35
    ctx.beginPath()
    ctx.arc(5.1, -3.15, 1.05, 0, Math.PI * 2)
    ctx.stroke()
    ctx.fillStyle = root.bikeGold
    ctx.beginPath()
    ctx.arc(5.1, -3.15, 0.32, 0, Math.PI * 2)
    ctx.fill()

    // Big wheels in front of the shell so the arches cut away cleanly.
    root.drawBikeWheel(ctx, 0, -2.73, 2.73, spin, blur)
    root.drawBikeWheel(ctx, root.bikeFrontX, -2.64, 2.64, spinF, blur)

    // Swingarm and raked fork over the wheels.
    ctx.lineCap = "round"
    ctx.strokeStyle = root.bikeSilver
    ctx.lineWidth = 1.0
    ctx.beginPath()
    ctx.moveTo(0, -2.45)
    ctx.lineTo(3.6, -3.9)
    ctx.stroke()

    ctx.strokeStyle = root.bikeGold
    ctx.lineWidth = 0.62
    ctx.beginPath()
    ctx.moveTo(root.bikeFrontX, -2.64)
    ctx.lineTo(16.0, -4.0)
    ctx.stroke()

    ctx.strokeStyle = root.bikeSilverHi
    ctx.lineWidth = 0.72
    ctx.beginPath()
    ctx.moveTo(16.0, -4.0)
    ctx.lineTo(14.9, -4.7)
    ctx.lineTo(13.6, -7.5)
    ctx.stroke()

    // Clip-on grip and a bar-end mirror nub.
    ctx.strokeStyle = root.bikePanel
    ctx.lineWidth = 0.88
    ctx.beginPath()
    ctx.moveTo(13.45, -7.55)
    ctx.lineTo(14.35, -7.35)
    ctx.stroke()
    ctx.strokeStyle = root.bikeSilverHi
    ctx.lineWidth = 0.35
    ctx.beginPath()
    ctx.moveTo(14.0, -7.4)
    ctx.lineTo(14.35, -8.1)
    ctx.stroke()
    ctx.fillStyle = root.bikePanel
    ctx.beginPath()
    ctx.arc(14.4, -8.25, 0.55, 0, Math.PI * 2)
    ctx.fill()

    // Low exhaust stub with gold collar.
    ctx.strokeStyle = root.bikeSilver
    ctx.lineWidth = 0.95
    ctx.beginPath()
    ctx.moveTo(5.5, -2.05)
    ctx.lineTo(2.6, -2.35)
    ctx.stroke()
    ctx.strokeStyle = root.bikeGold
    ctx.lineWidth = 0.8
    ctx.beginPath()
    ctx.moveTo(2.95, -2.31)
    ctx.lineTo(2.45, -2.4)
    ctx.stroke()

    // Seat scoop sunk into the pod, piped in gold.
    ctx.fillStyle = root.bikePanel
    ctx.beginPath()
    ctx.moveTo(1.5, -7.25)
    ctx.quadraticCurveTo(4.5, -6.82, 7.6, -7.25)
    ctx.lineTo(7.85, -6.6)
    ctx.quadraticCurveTo(4.5, -6.32, 1.5, -6.65)
    ctx.closePath()
    ctx.fill()
    ctx.strokeStyle = root.bikeGold
    ctx.lineWidth = 0.28
    ctx.beginPath()
    ctx.moveTo(1.7, -7.22)
    ctx.quadraticCurveTo(4.5, -6.8, 7.5, -7.2)
    ctx.stroke()

    // Recumbent rider, sunk low in the shell: rim light first then the dark
    // suit so it reads on a dark bar.
    ctx.lineCap = "round"
    ctx.strokeStyle = "#6B5C94"
    ctx.lineWidth = 2.5
    ctx.beginPath()
    ctx.moveTo(4.6, -6.75)
    ctx.quadraticCurveTo(6.1, -7.9, 7.9, -8.75)
    ctx.stroke()
    ctx.strokeStyle = "#241D33"
    ctx.lineWidth = 1.8
    ctx.beginPath()
    ctx.moveTo(4.6, -6.75)
    ctx.quadraticCurveTo(6.1, -7.9, 7.9, -8.75)
    ctx.stroke()

    // Arm reaching to the clip-ons.
    ctx.strokeStyle = "#6B5C94"
    ctx.lineWidth = 1.55
    ctx.beginPath()
    ctx.moveTo(7.9, -8.7)
    ctx.lineTo(10.4, -8.0)
    ctx.lineTo(13.45, -7.55)
    ctx.stroke()
    ctx.strokeStyle = "#241D33"
    ctx.lineWidth = 1.0
    ctx.beginPath()
    ctx.moveTo(7.9, -8.7)
    ctx.lineTo(10.4, -8.0)
    ctx.lineTo(13.45, -7.55)
    ctx.stroke()

    // Leg bent, boot on the peg.
    ctx.strokeStyle = "#6B5C94"
    ctx.lineWidth = 1.7
    ctx.beginPath()
    ctx.moveTo(4.5, -6.65)
    ctx.lineTo(2.8, -6.05)
    ctx.lineTo(1.5, -5.35)
    ctx.stroke()
    ctx.strokeStyle = "#241D33"
    ctx.lineWidth = 1.15
    ctx.beginPath()
    ctx.moveTo(4.5, -6.65)
    ctx.lineTo(2.8, -6.05)
    ctx.lineTo(1.5, -5.35)
    ctx.stroke()

    // Helmet just proud of the crest, cyan visor.
    ctx.fillStyle = "#2E2542"
    ctx.beginPath()
    ctx.arc(9.3, -9.5, 1.45, 0, Math.PI * 2)
    ctx.fill()
    ctx.strokeStyle = "#6B5C94"
    ctx.lineWidth = 0.45
    ctx.beginPath()
    ctx.arc(9.3, -9.5, 1.45, Math.PI * 0.85, Math.PI * 1.75)
    ctx.stroke()
    ctx.strokeStyle = "#8AF8FF"
    ctx.lineWidth = 0.5
    ctx.beginPath()
    ctx.arc(9.3, -9.5, 1.02, -0.5, 0.7)
    ctx.stroke()

    // Tail-light cluster.
    var tailGlow = ctx.createRadialGradient(-2.4, -5.0, 0, -2.4, -5.0, 1.5)
    tailGlow.addColorStop(0, "rgba(255,74,58,0.55)")
    tailGlow.addColorStop(1, "rgba(255,74,58,0)")
    ctx.fillStyle = tailGlow
    ctx.beginPath()
    ctx.arc(-2.4, -5.0, 1.5, 0, Math.PI * 2)
    ctx.fill()
    ctx.fillStyle = root.bikeTail
    for (var tl = 0; tl < 3; tl++) {
      ctx.beginPath()
      ctx.arc(-2.42, -5.32 + tl * 0.32, 0.26, 0, Math.PI * 2)
      ctx.fill()
    }

    // Round nose headlight with bloom.
    var beam = ctx.createRadialGradient(19.2, -4.95, 0, 19.2, -4.95, 2.4)
    beam.addColorStop(0, "rgba(220,245,255,0.55)")
    beam.addColorStop(1, "rgba(220,245,255,0)")
    ctx.fillStyle = beam
    ctx.beginPath()
    ctx.arc(19.2, -4.95, 2.4, 0, Math.PI * 2)
    ctx.fill()
    ctx.fillStyle = "#FFFFFF"
    ctx.beginPath()
    ctx.arc(19.2, -4.95, 0.85, 0, Math.PI * 2)
    ctx.fill()
  }

  FrameAnimation {
    running: root.bikeAnimating
    onTriggered: {
      root.bikeTick(Math.min(0.05, frameTime))
      canvas.requestPaint()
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

  implicitWidth: (root.vertical ? root.barSize : row.implicitWidth) + trailingGap
  implicitHeight: root.vertical ? row.implicitHeight : root.barSize

  Canvas {
    id: canvas
    // Room past the widget's edges for the bike.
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

      // The bike rides on the dot you are on.
      root.paintBike(ctx, cross)
    }
  }

  Connections {
    target: root
    function onFgChanged() { canvas.requestPaint() }
  }
  Connections {
    target: Color
    function onAccentChanged() { canvas.requestPaint() }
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
