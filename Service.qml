import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

Item {
  id: root

  // Injected by omarchy-shell when mounted as a service plugin.
  property var shell: null
  property var manifest: null

  readonly property string homeDir: Quickshell.env("HOME") || ""
  readonly property string configDir: {
    var xdg = Quickshell.env("XDG_CONFIG_HOME")
    return xdg && xdg.length > 0 ? xdg : homeDir + "/.config"
  }
  readonly property string dataDir: {
    var xdg = Quickshell.env("XDG_DATA_HOME")
    return (xdg && xdg.length > 0 ? xdg : homeDir + "/.local/share") + "/hands-off"
  }
  readonly property string stateDir: {
    var xdg = Quickshell.env("XDG_STATE_HOME")
    return (xdg && xdg.length > 0 ? xdg : homeDir + "/.local/state") + "/hands-off"
  }
  readonly property string configPath: configDir + "/omarchy/hands-off.json"
  readonly property string statsPath: stateDir + "/stats.json"
  readonly property string snapshotPath: stateDir + "/state.json"
  readonly property string pythonBin: dataDir + "/.venv/bin/python"
  readonly property string pluginDir: {
    var resolved = String(Qt.resolvedUrl("."))
    var path = resolved.indexOf("file://") === 0 ? resolved.slice(7) : resolved
    return path.replace(/\/+$/, "")
  }
  readonly property string watcherScript: pluginDir + "/watcher.py"
  readonly property string setupScript: pluginDir + "/setup.sh"

  // Watcher runtime state
  property string watchState: "starting"
  property bool handsNear: false
  property string zone: ""
  property bool faceVisible: false
  property string activeCamera: ""
  property var cameras: []
  property string watcherError: ""

  // Config + daily stats
  property var config: Model.defaultConfig()
  property string statsDate: Model.todayKey(Date.now())
  property int todayCount: 0
  property double streakStartMs: Date.now()
  property bool shuttingDown: false
  property int restartAttempts: 0

  // Deterrent overlay state
  property bool overlayOpen: false
  property string overlayZone: ""
  property bool overlayIsTest: false
  property double overlayOpenedAt: 0
  property int overlayElapsedMs: 0
  readonly property int overlayLockMs: Math.max(2000, Number(config.overlaySeconds || 4) * 1000)
  readonly property int overlayRemainingSeconds: Math.max(0, Math.ceil((overlayLockMs - overlayElapsedMs) / 1000))
  readonly property real overlayProgress: Math.max(0, Math.min(1, overlayElapsedMs / overlayLockMs))
  readonly property bool overlayWaitingForHands: overlayOpen && !overlayIsTest && handsNear
    && overlayElapsedMs >= overlayLockMs && overlayElapsedMs < overlayLockMs + 3000
  readonly property bool overlayCanDismiss: overlayOpen
    && overlayElapsedMs >= overlayLockMs
    && (overlayIsTest || !handsNear || overlayElapsedMs >= overlayLockMs + 3000)

  readonly property bool sessionLocked: !!(shell && shell.sessionLocked)

  onSessionLockedChanged: {
    if (config.sessionLocked !== sessionLocked) {
      updateConfigField("sessionLocked", sessionLocked)
    }
  }

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  FileView {
    id: configFile
    path: root.configPath
    printErrors: false
    preload: false
    blockAllReads: true
  }

  FileView {
    id: statsFile
    path: root.statsPath
    printErrors: false
    preload: false
    blockAllReads: true
  }

  FileView {
    id: snapshotFile
    path: root.snapshotPath
    printErrors: false
    preload: false
    blockAllReads: true
  }

  function ensureTodayRollover() {
    var today = Model.todayKey(Date.now())
    if (today !== statsDate) {
      statsDate = today
      todayCount = 0
      streakStartMs = Date.now()
      saveStats()
    }
  }

  function loadPersisted() {
    configFile.reload()
    var rawCfg = configFile.text()
    if (rawCfg && rawCfg.trim().length > 0) {
      try {
        config = Model.sanitizeConfig(JSON.parse(rawCfg))
      } catch (e) {
        config = Model.defaultConfig()
      }
    } else {
      config = Model.defaultConfig()
    }
    config.sessionLocked = sessionLocked
    saveConfig()

    statsFile.reload()
    var rawStats = statsFile.text()
    var today = Model.todayKey(Date.now())
    if (rawStats && rawStats.trim().length > 0) {
      try {
        var parsed = JSON.parse(rawStats)
        if (parsed && parsed.date === today) {
          statsDate = today
          todayCount = Math.max(0, Math.min(99999, Math.round(Number(parsed.todayCount) || 0)))
          streakStartMs = Number(parsed.streakStartMs) > 0 ? Number(parsed.streakStartMs) : Date.now()
        } else {
          statsDate = today
          todayCount = 0
          streakStartMs = Date.now()
        }
      } catch (e) {
        statsDate = today
        todayCount = 0
        streakStartMs = Date.now()
      }
    } else {
      statsDate = today
      todayCount = 0
      streakStartMs = Date.now()
    }
    saveStats()
    writeSnapshot()
  }

  function saveConfig() {
    configFile.setText(JSON.stringify(config, null, 2) + "\n")
  }

  function saveStats() {
    statsFile.setText(JSON.stringify({
      date: statsDate,
      todayCount: todayCount,
      streakStartMs: streakStartMs
    }, null, 2) + "\n")
  }

  function snapshotObject() {
    return {
      watchState: watchState,
      handsNear: handsNear,
      zone: zone,
      faceVisible: faceVisible,
      overlayOpen: overlayOpen,
      todayCount: todayCount,
      streakStartMs: streakStartMs,
      activeCamera: activeCamera,
      cameras: cameras,
      error: watcherError,
      config: config
    }
  }

  function writeSnapshot() {
    snapshotFile.setText(JSON.stringify(snapshotObject()) + "\n")
  }

  function updateConfigField(key, value) {
    var next = JSON.parse(JSON.stringify(config))
    next[key] = value
    config = Model.sanitizeConfig(next)
    saveConfig()
    writeSnapshot()
  }

  function toggleEnabled() {
    var nowSec = Date.now() / 1000
    var currentlyPaused = !config.enabled || (config.pausedUntil > nowSec)
    var next = JSON.parse(JSON.stringify(config))
    if (currentlyPaused) {
      next.enabled = true
      next.pausedUntil = 0
    } else {
      next.enabled = false
      next.pausedUntil = 0
    }
    config = Model.sanitizeConfig(next)
    saveConfig()
    writeSnapshot()
  }

  function snooze(minutes) {
    var mins = Math.max(1, Math.min(240, Math.round(Number(minutes) || 15)))
    var next = JSON.parse(JSON.stringify(config))
    next.enabled = true
    next.pausedUntil = Math.floor(Date.now() / 1000) + mins * 60
    config = Model.sanitizeConfig(next)
    saveConfig()
    dismissOverlay(true)
    writeSnapshot()
  }

  function resumeNow() {
    var next = JSON.parse(JSON.stringify(config))
    next.enabled = true
    next.pausedUntil = 0
    config = Model.sanitizeConfig(next)
    saveConfig()
    writeSnapshot()
  }

  function resetStats() {
    statsDate = Model.todayKey(Date.now())
    todayCount = 0
    streakStartMs = Date.now()
    saveStats()
    writeSnapshot()
  }

  function triggerOverlay(triggerZone, isTest) {
    if (sessionLocked) return
    overlayZone = triggerZone || "face"
    overlayIsTest = !!isTest
    overlayOpenedAt = Date.now()
    overlayElapsedMs = 0
    overlayOpen = true
    overlayTickTimer.restart()
    writeSnapshot()
  }

  function dismissOverlay(force) {
    if (!overlayOpen) return
    if (!force && !overlayCanDismiss) return
    overlayOpen = false
    overlayIsTest = false
    overlayTickTimer.stop()
    writeSnapshot()
  }

  function handleWatcherLine(line) {
    var msg = Model.parseWatcherLine(line)
    if (!msg) return
    restartAttempts = 0
    ensureTodayRollover()

    watchState = msg.watchState
    handsNear = msg.handsNear
    zone = msg.zone
    faceVisible = msg.faceVisible
    activeCamera = msg.activeCamera
    cameras = msg.cameras
    watcherError = msg.error

    if (msg.event === "alert") {
      todayCount = todayCount + 1
      streakStartMs = Date.now()
      saveStats()
      triggerOverlay(msg.zone || "face", false)
    } else {
      writeSnapshot()
    }
  }

  function overlayHeadline() {
    if (overlayZone === "mouth") return strings.t("overlay.headline.mouth")
    if (overlayZone === "nose") return strings.t("overlay.headline.nose")
    if (overlayZone === "face") return strings.t("overlay.headline.face")
    return strings.t("overlay.headline.default")
  }

  function overlayButtonLabel() {
    if (overlayElapsedMs < overlayLockMs) {
      return strings.t("overlay.wait").arg(Commons.I18n.formatNumber(overlayRemainingSeconds))
    }
    if (overlayWaitingForHands) {
      return strings.t("overlay.lowerHands")
    }
    return strings.t("overlay.continue")
  }

  Timer {
    id: overlayTickTimer
    interval: 100
    repeat: true
    onTriggered: {
      if (!root.overlayOpen) {
        stop()
        return
      }
      root.overlayElapsedMs = Math.max(0, Date.now() - root.overlayOpenedAt)
    }
  }

  Timer {
    id: restartTimer
    interval: 5000
    repeat: false
    onTriggered: {
      if (!root.shuttingDown && !watcherProc.running) {
        watcherProc.running = true
      }
    }
  }

  Process {
    id: ensureDirProc
    command: [
      "bash", "-c",
      'mkdir -p -- "$1"; ' +
      'if [ -x "$2" ] && [ -f "$3/hand_landmarker.task" ] && [ -f "$3/face_landmarker.task" ] && [ -f "$3/pose_landmarker_lite.task" ]; then echo ready; else echo setup; fi',
      "_",
      root.stateDir,
      root.pythonBin,
      root.dataDir + "/models"
    ]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.loadPersisted()
        if (root.shuttingDown) return
        if (text.trim() === "ready") {
          watcherProc.running = true
        } else {
          root.watchState = "installing"
          root.writeSnapshot()
          setupProc.running = true
        }
      }
    }
  }

  Process {
    id: setupProc
    command: ["bash", root.setupScript]
    onExited: function(exitCode) {
      if (root.shuttingDown) return
      if (exitCode === 0) {
        root.watchState = "starting"
        root.watcherError = ""
        root.writeSnapshot()
        watcherProc.running = true
      } else {
        root.watchState = "error"
        root.watcherError = "Setup failed (exit " + exitCode + "). Run setup.sh in terminal."
        root.writeSnapshot()
      }
    }
  }

  Process {
    id: watcherProc
    command: [root.pythonBin, root.watcherScript]
    stdout: SplitParser {
      onRead: function(line) { root.handleWatcherLine(line) }
    }
    onExited: function(exitCode) {
      if (root.shuttingDown) return
      if (root.restartAttempts < 5) {
        root.restartAttempts += 1
        root.watchState = "starting"
        root.writeSnapshot()
        restartTimer.restart()
      } else {
        root.watchState = "error"
        root.watcherError = "Watcher exited (" + exitCode + ")"
        root.writeSnapshot()
      }
    }
  }

  Component.onCompleted: {
    ensureDirProc.running = true
  }

  Component.onDestruction: {
    shuttingDown = true
    overlayTickTimer.stop()
    restartTimer.stop()
    setupProc.running = false
    watcherProc.running = false
    // When removed via the Omarchy menu or `omarchy plugin remove`, the shell
    // disables this service first and deletes the plugin directory milliseconds
    // later. Check after a brief delay: if manifest.json is gone, wipe all
    // runtime data, models, state, and config cleanly. If still installed
    // (disable, reload, update, or shell restart), leave everything untouched.
    if (root.pluginDir && root.dataDir.indexOf("/hands-off") !== -1) {
      Quickshell.execDetached([
        "bash", "-c",
        'for _ in 1 2; do sleep 2; if [ ! -e "$1/manifest.json" ]; then rm -rf -- "$2" "$3" "$4"; exit 0; fi; done',
        "_",
        root.pluginDir,
        root.dataDir,
        root.stateDir,
        root.configPath
      ])
    }
  }

  ShellIpc {
    target: "hands-off"

    function status(): string {
      return JSON.stringify(root.snapshotObject())
    }

    function toggle(): string {
      root.toggleEnabled()
      return root.config.enabled ? "enabled" : "paused"
    }

    function pause(minutes: string): string {
      root.snooze(Number(minutes) || 15)
      return "paused"
    }

    function resume(): string {
      root.resumeNow()
      return "resumed"
    }

    function setConfig(key: string, valueJson: string): string {
      var parsed = null
      try {
        parsed = JSON.parse(valueJson)
      } catch (e) {
        parsed = valueJson
      }
      root.updateConfigField(String(key || ""), parsed)
      return "ok"
    }

    function resetStats(): string {
      root.resetStats()
      return "ok"
    }

    function testOverlay(): string {
      root.triggerOverlay("mouth", true)
      return "ok"
    }

    function dismissOverlay(): string {
      root.dismissOverlay(true)
      return "ok"
    }
  }

  // Multi-screen deterrent overlay: covers every connected monitor so the
  // intervention cannot be ignored on a secondary display.
  Variants {
    model: Quickshell.screens

    PanelWindow {
      id: overlayWin
      required property var modelData

      screen: modelData
      visible: root.overlayOpen || scrimFade.opacity > 0.01
      anchors { top: true; left: true; bottom: true; right: true }
      color: "transparent"
      exclusionMode: ExclusionMode.Ignore
      WlrLayershell.layer: WlrLayer.Overlay
      WlrLayershell.namespace: "gustavo-hands-off-overlay"
      WlrLayershell.keyboardFocus: root.overlayOpen ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

      Item {
        id: scrimFade
        anchors.fill: parent
        opacity: root.overlayOpen ? 1 : 0
        focus: root.overlayOpen

        LayoutMirroring.enabled: Commons.I18n.rightToLeft
        LayoutMirroring.childrenInherit: true

        Behavior on opacity {
          NumberAnimation {
            duration: Style.duration(root.overlayOpen ? 180 : 120)
            easing.type: Easing.OutCubic
          }
        }

        Keys.onPressed: function(event) {
          if (!root.overlayOpen) return
          // Emergency bypass: Shift+Esc always dismisses immediately
          if (event.key === Qt.Key_Escape && (event.modifiers & Qt.ShiftModifier)) {
            root.dismissOverlay(true)
            event.accepted = true
            return
          }
          if (event.key === Qt.Key_Escape || event.key === Qt.Key_Return
              || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
            if (root.overlayCanDismiss) root.dismissOverlay(false)
            event.accepted = true
          }
        }

        // Translucent dark backdrop
        Rectangle {
          anchors.fill: parent
          color: Util.alpha(Commons.Color.background, 0.80)
        }

        // Centered intervention card
        BorderSurface {
          id: card
          anchors.centerIn: parent
          width: Math.min(parent.width - Style.space(48), Style.space(440))
          height: cardCol.implicitHeight + Style.space(48)
          radius: Style.cornerRadius
          color: Util.alpha(Commons.Color.popups.background, 0.98)
          borderSpec: Border.flat(
            root.handsNear && !root.overlayIsTest ? Commons.Color.urgent : Commons.Color.accent,
            Math.max(2, Style.space(2))
          )
          scale: root.overlayOpen ? 1.0 : 0.96

          Behavior on scale {
            NumberAnimation {
              duration: Style.duration(root.overlayOpen ? 180 : 120)
              easing.type: Easing.Bezier
              easing.bezierCurve: Style.easeOut
            }
          }

          Column {
            id: cardCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.leftMargin: Style.space(28)
            anchors.rightMargin: Style.space(28)
            spacing: Style.space(14)

            // Icon + badge
            Row {
              anchors.horizontalCenter: parent.horizontalCenter
              spacing: Style.space(10)

              PlainText {
                text: "\u{F1831}"
                color: root.handsNear && !root.overlayIsTest ? Commons.Color.urgent : Commons.Color.accent
                font.family: Style.font.family
                font.pixelSize: Style.font.displayLarge * 1.4
                anchors.verticalCenter: parent.verticalCenter
              }
            }

            // Headline
            PlainText {
              width: parent.width
              horizontalAlignment: Text.AlignHCenter
              text: root.overlayHeadline()
              color: Commons.Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.title * 1.25
              font.bold: true
              wrapMode: Text.WordWrap
            }

            // Guidance subtitle
            PlainText {
              width: parent.width
              horizontalAlignment: Text.AlignHCenter
              text: strings.t("overlay.subtitle")
              color: Qt.darker(Commons.Color.popups.text, 1.35)
              font.family: Style.font.family
              font.pixelSize: Style.font.body
              wrapMode: Text.WordWrap
            }

            // Live hand-position feedback pill
            BorderSurface {
              anchors.horizontalCenter: parent.horizontalCenter
              width: livePillText.implicitWidth + Style.space(24)
              height: livePillText.implicitHeight + Style.space(12)
              radius: height / 2
              color: root.overlayIsTest
                ? Style.normalFillFor(Commons.Color.popups.text, Commons.Color.accent)
                : (root.handsNear
                  ? Util.alpha(Commons.Color.urgent, 0.22)
                  : Style.selectedFillFor(Commons.Color.popups.text, Commons.Color.accent))
              borderSpec: Border.flat(
                root.overlayIsTest
                  ? Commons.Color.accent
                  : (root.handsNear ? Commons.Color.urgent : Commons.Color.accent),
                1
              )

              PlainText {
                id: livePillText
                anchors.centerIn: parent
                text: root.overlayIsTest
                  ? strings.t("overlay.live.test")
                  : (root.handsNear ? strings.t("overlay.live.near") : strings.t("overlay.live.clear"))
                color: root.handsNear && !root.overlayIsTest ? Commons.Color.urgent : Commons.Color.popups.text
                font.family: Style.font.family
                font.pixelSize: Style.font.bodySmall
                font.bold: true
              }
            }

            // Friction countdown progress bar
            Rectangle {
              width: parent.width
              height: Math.max(4, Style.space(6))
              radius: height / 2
              color: Util.alpha(Commons.Color.popups.text, 0.16)

              Rectangle {
                anchors.left: parent.left
                height: parent.height
                radius: parent.radius
                width: parent.width * root.overlayProgress
                color: root.overlayCanDismiss ? Commons.Color.accent : Commons.Color.urgent

                Behavior on width {
                  NumberAnimation { duration: Style.duration(95); easing.type: Easing.Linear }
                }
              }
            }

            // Action buttons
            Row {
              anchors.horizontalCenter: parent.horizontalCenter
              spacing: Style.space(10)

              Button {
                text: root.overlayButtonLabel()
                bordered: true
                selected: root.overlayCanDismiss
                enabled: root.overlayCanDismiss
                opacity: enabled ? 1.0 : 0.65
                foreground: Commons.Color.popups.text
                accent: Commons.Color.accent
                onClicked: root.dismissOverlay(false)
              }

              Button {
                text: strings.t("overlay.snooze")
                bordered: true
                foreground: Commons.Color.popups.text
                accent: Commons.Color.accent
                onClicked: root.snooze(15)
              }
            }

            // Keyboard hint
            PlainText {
              width: parent.width
              horizontalAlignment: Text.AlignHCenter
              text: strings.t("overlay.hint")
              color: Qt.darker(Commons.Color.popups.text, 1.7)
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }
          }
        }
      }
    }
  }
}
