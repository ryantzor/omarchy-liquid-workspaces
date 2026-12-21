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

  Component.onCompleted: refresh()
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
  // little splash.

  readonly property color fg: root.bar && root.bar.barForeground !== undefined ? root.bar.barForeground : Color.foreground
  readonly property real slotSize: Style.space(22)
  readonly property real thickness: Math.max(8, Math.round(root.barSize * 0.36))
  readonly property real pillLength: Math.round(root.slotSize * 0.78)
  readonly property real dotSize: Math.max(4, Math.round(root.thickness * 0.55))
  readonly property real trailingGap: root.vertical ? 0 : Style.spaceReal(1.5)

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
    var a = root.fg, b = Color.accent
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
    var count = 4 + Math.floor(Math.random() * 3)
    for (var i = 0; i < count; i++) {
      next.push({
        u: at + (Math.random() - 0.5) * root.pillLength * 0.6,
        v: (Math.random() - 0.5) * root.thickness * 0.4,
        vu: (Math.random() * 50 + 10) * dir * (Math.random() < 0.3 ? -1 : 1),
        vv: (Math.random() < 0.5 ? -1 : 1) * (Math.random() * 40 + 30),
        r: Math.random() * 1.3 + 1,
        life: 1
      })
    }
    root.drops = next
  }

  onShownIndexChanged: Qt.callLater(root.moveTo)
  onIdsChanged: Qt.callLater(root.moveTo)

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

  FrameAnimation {
    running: flow.running || root.drops.length > 0
    onTriggered: {
      var dt = Math.min(0.05, frameTime)
      if (root.drops.length > 0) {
        var next = []
        for (var i = 0; i < root.drops.length; i++) {
          var p = root.drops[i]
          p.u += p.vu * dt
          p.v += p.vv * dt
          p.vv += 260 * dt * (p.vv < 0 ? 1 : 0.6)
          p.life -= dt / 0.55
          if (p.life > 0) next.push(p)
        }
        root.drops = next
      }
      canvas.requestPaint()
      if (splashWindow.visible) splashCanvas.requestPaint()
    }
  }

  // ---- splash past the bar
  //
  // The bar's surface is only as thick as the bar, so drops that leave it are
  // drawn on a click-through layer along the same edge. The bar draws the part
  // of a drop inside its strip and this layer the part outside, so it is
  // seamless whichever surface the compositor stacks on top.

  readonly property var barWindow: root.QsWindow.window
  readonly property string edge: root.bar && root.bar.position ? root.bar.position : (root.vertical ? "left" : "top")
  readonly property real splashReach: 240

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

    anchors {
      top: root.edge === "top" || root.vertical
      bottom: root.edge === "bottom" || root.vertical
      left: root.edge === "left" || !root.vertical
      right: root.edge === "right" || !root.vertical
    }
    implicitWidth: root.vertical ? (root.barWindow ? root.barWindow.width : root.barSize) + root.splashReach : 0
    implicitHeight: root.vertical ? 0 : (root.barWindow ? root.barWindow.height : root.barSize) + root.splashReach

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
    // Room past the widget's edges for the splash.
    readonly property real spill: Style.space(10)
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
        onXChanged: Qt.callLater(root.moveTo)
        onYChanged: Qt.callLater(root.moveTo)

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
