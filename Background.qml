// dan.background — clone of omarchy.background that plays animated wallpapers.
//
// The stock plugin draws every wallpaper with a plain Image, which shows only
// the first frame of a GIF or animated WebP. This clone routes those formats
// through AnimatedImage instead, so a theme can ship looping clips in its
// backgrounds/ folder. Static images behave exactly as before.
//
// Frames are decoded on the fly (cache: false) so a full-screen loop does not
// pin hundreds of megabytes of RGBA in memory. Playback pauses on battery by
// default and can be driven over IPC:
//   omarchy-shell background pause | play | togglePlay
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Services.UPower
import QtQuick
import QtQuick.Effects
import QtQuick.Shapes
import qs.Commons
import qs.Commons as Commons
import qs.Ui

Item {
  id: root

  readonly property string home: Quickshell.env("HOME")
  readonly property string stateHome: home + "/.local/state"
  readonly property string currentBackgroundLink: stateHome + "/omarchy/current/background"

  // --- animation controls -------------------------------------------------
  property bool pauseOnBattery: true
  property bool pausedByUser: false
  readonly property bool playing: !pausedByUser && !(pauseOnBattery && UPower.onBattery)

  function isAnimated(path) {
    return /\.(gif|webp|apng|mng)$/i.test(String(path || ""))
  }

  // Debug aids: frame index of the displayed wallpaper on the first screen,
  // and a PNG grab of the wallpaper item as the background layer renders it
  // (independent of whatever windows sit on top of it).
  property int baseFrame: -1
  property var panels: []
  property var panelItems: []

  // Once every screen's base surface shows the new wallpaper, drop the old
  // and incoming surfaces so their decoders stop.
  function finishTransitionIfReady() {
    if (!finishingTransition) return
    for (var i = 0; i < panels.length; i++) if (!panels[i].isReady()) return
    incomingBackground = ""
    oldBackground = ""
    finishingTransition = false
  }

  function debugState() {
    return JSON.stringify({
      displayed: displayedBackground, incoming: incomingBackground, old: oldBackground,
      finishing: finishingTransition, reveal: revealProgress, playing: playing, frame: baseFrame,
      panels: panelItems.map(function(p) { return p.describe() })
    })
  }

  function snapshot(path) {
    if (!panels.length) return
    panels[0].grabToImage(function(result) {
      result.saveToFile(String(path))
    })
  }

  property string currentBackground: ""
  property string displayedBackground: ""
  property string incomingBackground: ""
  property string oldBackground: ""
  property bool finishingTransition: false
  property int backgroundVersion: 0
  property int revealStartedVersion: -1
  property int pendingThemeVersion: -1
  property string pendingColorsRaw: ""
  property string pendingShellRaw: ""
  property real revealProgress: 1

  function imageUrl(path) {
    return Util.fileUrl(path)
  }

  // omarchy-theme-set replaces the whole current theme directory, so a wallpaper
  // path can stay identical while the file behind it is a new inode. A plain
  // Image just keeps its cached pixmap, but an AnimatedImage whose file vanished
  // mid-loop is dead (status Error, last frame frozen) and an unchanged source
  // never reloads it. Blank the path first so the surfaces load the new file.
  function showBackground(path) {
    if (displayedBackground === path && isAnimated(path)) displayedBackground = ""
    displayedBackground = path
  }

  function refreshBackground() {
    if (!readlinkProc.running) readlinkProc.running = true
  }

  function setBackground(path, instant) {
    transitionBackground("", path, path, instant, false)
  }

  function transitionBackground(fromPath, path, finalPath, instant, force) {
    path = String(path || "").trim()
    finalPath = String(finalPath || path).trim()
    fromPath = String(fromPath || "").trim()
    if (!path || (!force && finalPath === currentBackground)) return
    currentBackground = finalPath
    backgroundVersion += 1
    revealStartedVersion = -1

    revealAnimation.stop()
    finishingTransition = false

    if (instant || !displayedBackground) {
      oldBackground = ""
      incomingBackground = ""
      showBackground(path)
      revealProgress = 1
      return
    }

    oldBackground = fromPath || displayedBackground
    incomingBackground = path
    revealProgress = 0
  }

  function setPendingTheme(colorsB64, shellB64) {
    pendingColorsRaw = Util.decodeBase64(colorsB64)
    pendingShellRaw = Util.decodeBase64(shellB64)
    pendingThemeVersion = backgroundVersion
    pendingThemeFallbackTimer.restart()
  }

  function applyPendingTheme() {
    // Background polling can advance backgroundVersion while a theme switch is
    // pending; the latest theme payload should still apply.
    if (pendingThemeVersion < 0) return
    pendingThemeFallbackTimer.stop()
    Commons.Color.loadColors(pendingColorsRaw)
    // Commons.Color.loadShell also refreshes Style so the type scale flips with the
    // background reveal instead of waiting for a separate reload path.
    Commons.Color.loadShell(pendingShellRaw)
    Style.scheduleRefresh()
    pendingThemeVersion = -1
    pendingColorsRaw = ""
    pendingShellRaw = ""
  }

  function transitionBackgroundWithTheme(fromPath, path, finalPath, colorsB64, shellB64) {
    transitionBackground(fromPath, path, finalPath, false, true)
    setPendingTheme(colorsB64, shellB64)
    if (!incomingBackground || revealProgress >= 1) applyPendingTheme()
  }

  function startReveal(panel) {
    if (!incomingBackground) return
    panel.maskReady = true
    if (revealStartedVersion === backgroundVersion) return
    revealStartedVersion = backgroundVersion
    applyPendingTheme()
    revealAnimation.restart()
  }

  function openSelector() {
    if (!bgSwitchProc.running) bgSwitchProc.running = true
  }

  function openThemeSwitcher() {
    if (!themeSwitchProc.running) themeSwitchProc.running = true
  }

  Process {
    id: bgSwitchProc
    command: ["bash", "-c", "background=$(omarchy-theme-bg-switcher); [[ -n $background ]] && omarchy-theme-bg-set \"$background\""]
    onExited: root.refreshBackground()
  }

  Process {
    id: themeSwitchProc
    command: ["bash", "-c", "theme=$(omarchy-theme-switcher); [[ -n $theme ]] && omarchy-theme-set \"$theme\" >/dev/null 2>&1 &"]
    onExited: root.refreshBackground()
  }

  Process {
    id: readlinkProc
    command: ["readlink", "-f", root.currentBackgroundLink]
    stdout: StdioCollector {
      onStreamFinished: root.setBackground(String(text || "").trim(), false)
    }
  }

  IpcHandler {
    target: "background"

    function refresh(): void {
      root.refreshBackground()
    }

    function set(path: string): void {
      root.setBackground(path, false)
    }

    function setInstant(path: string): void {
      root.setBackground(path, true)
    }

    function transition(fromPath: string, path: string): void {
      root.transitionBackground(fromPath, path, path, false, false)
    }

    function themeTransition(fromPath: string, path: string, finalPath: string, colorsB64: string, shellB64: string): void {
      root.transitionBackgroundWithTheme(fromPath, path, finalPath, colorsB64, shellB64)
    }

    // Animated wallpaper controls.
    function pause(): void {
      root.pausedByUser = true
    }

    function play(): void {
      root.pausedByUser = false
    }

    function togglePlay(): void {
      root.pausedByUser = !root.pausedByUser
    }

    function isPlaying(): bool {
      return root.playing
    }

    function frame(): int {
      return root.baseFrame
    }

    function snapshot(path: string): void {
      root.snapshot(path)
    }

    function debugState(): string {
      return root.debugState()
    }
  }

  Timer {
    id: pendingThemeFallbackTimer
    interval: 300
    repeat: false
    onTriggered: root.applyPendingTheme()
  }

  NumberAnimation {
    id: revealAnimation
    target: root
    property: "revealProgress"
    from: 0
    to: 1
    duration: 420
    easing.type: Easing.InOutCubic
    onFinished: {
      if (root.incomingBackground) {
        // Flag first: AnimatedImage loads local files synchronously, so the
        // base surface can report Ready inside this very assignment. With the
        // stock order the flag was still false then, the clear never ran, and
        // the incoming surface kept decoding behind the base forever.
        root.finishingTransition = true
        root.showBackground(root.currentBackground || root.incomingBackground)
        root.finishTransitionIfReady()
      }
      root.revealProgress = 1
    }
  }

  Component.onCompleted: refreshBackground()

  // One wallpaper surface. Static files go through Image (async, cached, as
  // stock); gif/webp go through AnimatedImage so they actually move.
  component Frame: Item {
    id: frame
    property string path: ""
    property bool cacheStill: true
    property bool smoothStill: false
    property bool mipmapStill: false
    property bool reportFrame: false
    readonly property bool animated: root.isAnimated(path)
    readonly property int status: animated ? anim.status : still.status
    readonly property bool ready: status === Image.Ready
    // For status handlers. The `ready` binding above is refreshed only after
    // the handlers for a status change have run, so a handler that reads it
    // sees the previous value: false at the very moment the image lands,
    // and nothing re-checks later. Read the live surface instead.
    function isReady() {
      return (animated ? anim.status : still.status) === Image.Ready
    }
    function describe() {
      return { path: path, animated: animated, status: status, ready: ready,
               still: still.status, stillSrc: String(still.source), anim: anim.status, animSrc: String(anim.source) }
    }

    Image {
      id: still
      anchors.fill: parent
      source: frame.animated ? "" : root.imageUrl(frame.path)
      fillMode: Image.PreserveAspectCrop
      asynchronous: true
      cache: frame.cacheStill
      smooth: frame.smoothStill
      mipmap: frame.mipmapStill
      visible: !frame.animated
    }

    AnimatedImage {
      id: anim
      anchors.fill: parent
      source: frame.animated ? root.imageUrl(frame.path) : ""
      fillMode: Image.PreserveAspectCrop
      // Decode frames as they are shown; caching a full-screen loop would hold
      // every frame as raw RGBA in memory.
      cache: false
      smooth: true
      visible: frame.animated
      playing: frame.animated && frame.visible && root.playing
      onCurrentFrameChanged: if (frame.reportFrame) root.baseFrame = currentFrame
    }
  }

  Variants {
    model: Quickshell.screens

    PanelWindow {
      id: panel
      required property var modelData

      screen: modelData
      visible: !remapGuard.remapping
      anchors { top: true; bottom: true; left: true; right: true }

      ScreenMoveRemap {
        id: remapGuard
        window: panel
      }
      color: "transparent"
      // Keep render updates enabled. The background layer has been observed to
      // lose its committed buffer while parked with updatesEnabled=false,
      // leaving a black desktop until omarchy-shell is restarted.
      updatesEnabled: true

      property bool maskReady: false

      function maybeStartReveal() {
        if (!root.incomingBackground || root.revealProgress !== 0 || maskReady) return
        if (!incomingFrame.isReady()) return
        Qt.callLater(function() {
          if (!root.incomingBackground || root.revealProgress !== 0 || maskReady) return
          if (!incomingFrame.isReady()) return
          root.startReveal(panel)
        })
      }

      WlrLayershell.namespace: "omarchy-background"
      WlrLayershell.layer: WlrLayer.Background
      WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
      exclusionMode: ExclusionMode.Ignore

      Component.onCompleted: {
        root.panels = root.panels.concat([base])
        root.panelItems = root.panelItems.concat([panel])
      }
      function describe() {
        return { maskReady: maskReady, base: base.describe(), old: oldFrame.describe(), incoming: incomingFrame.describe() }
      }

      Frame {
        id: base
        anchors.fill: parent
        path: root.displayedBackground
        cacheStill: true
        reportFrame: panel.modelData === Quickshell.screens[0]
        onStatusChanged: if (status === Image.Ready) root.finishTransitionIfReady()
      }

      Frame {
        id: oldFrame
        anchors.fill: parent
        path: root.oldBackground
        cacheStill: false
        smoothStill: true
        mipmapStill: true
        visible: root.oldBackground !== "" && root.revealProgress < 1
        onStatusChanged: panel.maybeStartReveal()
      }

      Item {
        id: incomingLayer
        anchors.fill: parent
        visible: root.incomingBackground !== "" && incomingFrame.ready && (root.revealProgress >= 1 || panel.maskReady)
        layer.enabled: root.incomingBackground !== "" && root.revealProgress < 1
        layer.smooth: true
        layer.effect: MultiEffect {
          maskEnabled: true
          maskSource: revealMask
          maskThresholdMin: 0.5
          maskSpreadAtMin: 0.02
        }

        Frame {
          id: incomingFrame
          anchors.fill: parent
          path: root.incomingBackground
          cacheStill: false
          smoothStill: true
          mipmapStill: true
          onStatusChanged: panel.maybeStartReveal()
        }
      }

      Item {
        id: revealMask
        anchors.fill: parent
        visible: false
        layer.enabled: true

        readonly property real slant: -0.18
        readonly property real centerTop: width / 2 - slant * height / 2
        readonly property real centerBottom: width / 2 + slant * height / 2
        readonly property real reach: width / 2 + Math.abs(slant) * height / 2 + 4
        readonly property real spread: reach * root.revealProgress

        Shape {
          anchors.fill: parent
          antialiasing: true
          preferredRendererType: Shape.CurveRenderer
          ShapePath {
            fillColor: "white"
            strokeColor: "transparent"
            startX: revealMask.centerTop - revealMask.spread; startY: 0
            PathLine { x: revealMask.centerTop + revealMask.spread; y: 0 }
            PathLine { x: revealMask.centerBottom + revealMask.spread; y: revealMask.height }
            PathLine { x: revealMask.centerBottom - revealMask.spread; y: revealMask.height }
            PathLine { x: revealMask.centerTop - revealMask.spread; y: 0 }
          }
        }
      }

      Connections {
        target: root
        function onIncomingBackgroundChanged() {
          panel.maskReady = false
          panel.maybeStartReveal()
        }
        // AnimatedImage loads local files synchronously, so the incoming
        // surface can be Ready before transitionBackground() has reset
        // revealProgress to 0; re-check once it has.
        function onRevealProgressChanged() {
          if (root.revealProgress === 0) panel.maybeStartReveal()
        }
      }

      MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        onDoubleClicked: function(mouse) {
          if (mouse.button === Qt.RightButton) root.openThemeSwitcher()
          else root.openSelector()
          mouse.accepted = true
        }
      }
    }
  }
}
