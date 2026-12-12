import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

BarWidget {
  id: root
  moduleName: "gustavo.hands-off"
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  // Optional preview overrides for `omarchy agent look plugin --set ...`
  property string previewState: ""
  property int previewCount: -1
  property bool previewHandsNear: false
  property bool previewPopupOpen: false

  property bool popupOpen: false
  function close() { popupOpen = false }

  onPreviewPopupOpenChanged: {
    if (previewPopupOpen) popupOpen = true
  }

  // Direct service binding when running under omarchy.bar; falls back to
  // WatchedFile + IPC when running under custom bars (e.g. gustavo.notchbar)
  // or standalone preview harnesses.
  readonly property var service: bar && bar.shell && typeof bar.shell.serviceFor === "function"
    ? bar.shell.serviceFor("gustavo.hands-off") : null

  readonly property string homeDir: Quickshell.env("HOME") || ""
  readonly property string snapshotPath: {
    var xdg = Quickshell.env("XDG_STATE_HOME")
    return (xdg && xdg.length > 0 ? xdg : homeDir + "/.local/state") + "/hands-off/state.json"
  }

  WatchedFile {
    id: stateFile
    path: root.service ? "" : root.snapshotPath
  }

  readonly property var fileSnap: root.service ? null : Model.parseSnapshot(stateFile.text)

  readonly property string watchState: previewState !== ""
    ? previewState
    : (service ? String(service.watchState || "starting")
      : (fileSnap ? fileSnap.watchState : "starting"))
  readonly property bool handsNear: previewState !== ""
    ? previewHandsNear
    : (service ? !!service.handsNear : (fileSnap ? fileSnap.handsNear : false))
  readonly property bool overlayOpen: service ? !!service.overlayOpen : (fileSnap ? fileSnap.overlayOpen : false)
  readonly property int todayCount: previewCount >= 0
    ? previewCount
    : (service ? Number(service.todayCount || 0) : (fileSnap ? fileSnap.todayCount : 0))
  readonly property double streakStartMs: service
    ? Number(service.streakStartMs || 0)
    : (fileSnap ? fileSnap.streakStartMs : 0)
  readonly property string activeCamera: service
    ? String(service.activeCamera || "")
    : (fileSnap ? fileSnap.activeCamera : "")
  readonly property var cameras: service
    ? (service.cameras || [])
    : (fileSnap ? fileSnap.cameras : [])
  readonly property var config: service
    ? (service.config || Model.defaultConfig())
    : (fileSnap ? fileSnap.config : Model.defaultConfig())

  // Refresh streak minutes only while the popup is open (idle widget runs no timers)
  property double nowMs: Date.now()
  Timer {
    interval: 15000
    running: root.popupOpen
    repeat: true
    triggeredOnStart: true
    onTriggered: root.nowMs = Date.now()
  }

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  // Fallback IPC runner using argv arrays (never shell string interpolation)
  Process {
    id: ipcProc
    property var queue: []
    onExited: {
      if (queue.length > 0) {
        var next = queue.shift()
        ipcProc.command = next
        ipcProc.running = true
      }
    }
  }

  function callIpc(args) {
    var cmd = ["omarchy-shell", "hands-off"].concat(args)
    if (ipcProc.running) {
      ipcProc.queue.push(cmd)
    } else {
      ipcProc.command = cmd
      ipcProc.running = true
    }
  }

  function toggleWatching() {
    if (service) service.toggleEnabled()
    else callIpc(["toggle"])
  }

  function snooze15() {
    if (service) service.snooze(15)
    else callIpc(["pause", "15"])
  }

  function setCfg(key, value) {
    if (service) service.updateConfigField(key, value)
    else callIpc(["setConfig", String(key), JSON.stringify(value)])
  }

  function resetStats() {
    if (service) service.resetStats()
    else callIpc(["resetStats"])
  }

  function testOverlay() {
    popupOpen = false
    if (service) service.triggerOverlay("mouth", true)
    else callIpc(["testOverlay"])
  }

  function cycleCamera() {
    var choices = ["auto"]
    for (var i = 0; i < cameras.length; i++) {
      if (cameras[i] && cameras[i].device) choices.push(cameras[i].device)
    }
    var cur = config.camera || "auto"
    var idx = choices.indexOf(cur)
    var next = choices[(idx + 1) % choices.length]
    setCfg("camera", next)
  }

  function statusLabel() {
    var key = "status." + watchState
    return strings.t(key)
  }

  function streakLabel() {
    var secs = streakStartMs > 0 ? Math.max(0, (nowMs - streakStartMs) / 1000) : 0
    var d = Model.formatDurationMinutes(secs)
    if (d.hours > 0) {
      return strings.t("stats.streak.hoursMinutes")
        .arg(Commons.I18n.formatNumber(d.hours))
        .arg(Commons.I18n.formatNumber(d.minutes))
    }
    return strings.t("stats.streak.minutes").arg(Commons.I18n.formatNumber(d.minutes))
  }

  function cameraChoiceLabel() {
    if (!config.camera || config.camera === "auto") return strings.t("camera.auto")
    return Model.activeCameraLabel(cameras, config.camera, config.camera)
  }

  readonly property string glyphText: Model.barGlyph(watchState, handsNear, overlayOpen)
  readonly property bool urgentState: Model.isUrgent(watchState, handsNear, overlayOpen)
  readonly property bool dimmedState: Model.isDimmed(watchState)
  readonly property bool isManuallyPaused: !config.enabled || (config.pausedUntil > (nowMs / 1000))

  // Neutralize dynamic text passed to WidgetButton's shared tooltip sink
  readonly property string safeTooltip: Model.neutralizeMarkup(
    strings.t("tooltip.format")
      .arg(statusLabel())
      .arg(strings.tn("stats.catches", todayCount).arg(Commons.I18n.formatNumber(todayCount)))
  )

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.todayCount > 0 && !root.dimmedState
      ? root.glyphText + " " + Commons.I18n.formatNumber(root.todayCount)
      : root.glyphText
    active: root.urgentState
    opacity: root.dimmedState && !root.urgentState ? 0.58 : 1.0
    tooltipText: root.safeTooltip

    Behavior on opacity {
      NumberAnimation { duration: Style.duration(140); easing.type: Easing.OutCubic }
    }

    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) {
        root.toggleWatching()
      } else {
        root.popupOpen = !root.popupOpen
      }
    }
  }

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(324))
    contentHeight: popup.fittedContentHeight(column.implicitHeight)

    Column {
      id: column
      width: parent.width
      spacing: Style.space(10)

      // Header row: title + status pill
      Row {
        width: parent.width
        spacing: Style.space(8)

        PlainText {
          id: headerTitle
          text: strings.t("title")
          color: Commons.Color.popups.text
          font.family: Style.font.family
          font.pixelSize: Style.font.subtitle
          font.bold: true
          anchors.verticalCenter: parent.verticalCenter
        }

        Item {
          width: Math.max(0, parent.width - headerTitle.implicitWidth - statusBadge.width - parent.spacing * 2)
          height: 1
        }

        BorderSurface {
          id: statusBadge
          width: statusText.implicitWidth + Style.space(14)
          height: statusText.implicitHeight + Style.space(6)
          radius: height / 2
          color: root.urgentState
            ? Util.alpha(Commons.Color.urgent, 0.22)
            : (root.dimmedState
              ? Style.normalFillFor(Commons.Color.popups.text, Commons.Color.accent)
              : Style.selectedFillFor(Commons.Color.popups.text, Commons.Color.accent))
          borderSpec: Border.flat(
            root.urgentState ? Commons.Color.urgent : Commons.Color.accent,
            root.dimmedState && !root.urgentState ? 0 : 1
          )
          anchors.verticalCenter: parent.verticalCenter

          PlainText {
            id: statusText
            anchors.centerIn: parent
            text: root.statusLabel()
            color: root.urgentState ? Commons.Color.urgent : Commons.Color.popups.text
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            font.bold: true
          }
        }
      }

      // Stats row: Clean streak + Today catches
      Row {
        width: parent.width
        spacing: Style.space(8)

        BorderSurface {
          width: (parent.width - parent.spacing) / 2
          height: streakCol.implicitHeight + Style.space(14)
          radius: Style.cornerRadius
          color: Style.normalFillFor(Commons.Color.popups.text, Commons.Color.accent)
          borderSpec: Border.controlSpec("normal", Commons.Color.popups.text, Commons.Color.accent)

          Column {
            id: streakCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.leftMargin: Style.space(10)
            anchors.rightMargin: Style.space(10)
            spacing: Style.space(2)

            PlainText {
              text: strings.t("stats.streak")
              color: Qt.darker(Commons.Color.popups.text, 1.5)
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }

            PlainText {
              text: root.streakLabel()
              color: Commons.Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.title
              font.bold: true
            }
          }
        }

        BorderSurface {
          width: (parent.width - parent.spacing) / 2
          height: todayCol.implicitHeight + Style.space(14)
          radius: Style.cornerRadius
          color: Style.normalFillFor(Commons.Color.popups.text, Commons.Color.accent)
          borderSpec: Border.controlSpec("normal", Commons.Color.popups.text, Commons.Color.accent)

          Row {
            anchors.fill: parent
            anchors.leftMargin: Style.space(10)
            anchors.rightMargin: Style.space(6)

            Column {
              id: todayCol
              width: parent.width - resetBtn.width
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(2)

              PlainText {
                text: strings.t("stats.today")
                color: Qt.darker(Commons.Color.popups.text, 1.5)
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
              }

              PlainText {
                text: Commons.I18n.formatNumber(root.todayCount)
                color: root.todayCount > 0 ? Commons.Color.urgent : Commons.Color.popups.text
                font.family: Style.font.family
                font.pixelSize: Style.font.title
                font.bold: true
              }
            }

            Button {
              id: resetBtn
              iconText: "\u{F0450}"
              tooltipText: Model.neutralizeMarkup(strings.t("stats.reset"))
              foreground: Commons.Color.popups.text
              horizontalPadding: Style.space(6)
              verticalPadding: Style.space(6)
              anchors.verticalCenter: parent.verticalCenter
              onClicked: root.resetStats()
            }
          }
        }
      }

      // Quick actions: Pause/Resume, Snooze 15m, Test Overlay
      Row {
        width: parent.width
        spacing: Style.space(6)

        Button {
          width: (parent.width - parent.spacing * 2) * 0.44
          iconText: root.isManuallyPaused ? "\u{F040A}" : "\u{F03E4}"
          text: root.isManuallyPaused ? strings.t("action.resume") : strings.t("action.pause")
          bordered: true
          selected: !root.isManuallyPaused
          foreground: Commons.Color.popups.text
          onClicked: root.toggleWatching()
        }

        Button {
          width: (parent.width - parent.spacing * 2) * 0.28
          text: strings.t("action.snooze")
          tooltipText: Model.neutralizeMarkup(strings.t("action.snoozeTooltip"))
          bordered: true
          foreground: Commons.Color.popups.text
          onClicked: root.snooze15()
        }

        Button {
          width: (parent.width - parent.spacing * 2) * 0.28
          text: strings.t("action.test")
          tooltipText: Model.neutralizeMarkup(strings.t("action.testTooltip"))
          bordered: true
          foreground: Commons.Color.popups.text
          onClicked: root.testOverlay()
        }
      }

      PanelSeparator {
        width: parent.width
        foreground: Commons.Color.popups.text
      }

      // Track Mode selector
      Column {
        width: parent.width
        spacing: Style.space(4)

        PlainText {
          text: strings.t("track.label")
          color: Qt.darker(Commons.Color.popups.text, 1.45)
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          font.bold: true
        }

        Row {
          width: parent.width
          spacing: Style.space(6)

          Button {
            width: (parent.width - parent.spacing) / 2
            text: strings.t("track.all")
            bordered: true
            selected: root.config.trackMode === "all"
            foreground: Commons.Color.popups.text
            onClicked: root.setCfg("trackMode", "all")
          }

          Button {
            width: (parent.width - parent.spacing) / 2
            text: strings.t("track.mouth")
            bordered: true
            selected: root.config.trackMode === "mouth"
            foreground: Commons.Color.popups.text
            onClicked: root.setCfg("trackMode", "mouth")
          }
        }
      }

      // Sensitivity selector
      Column {
        width: parent.width
        spacing: Style.space(4)

        PlainText {
          text: strings.t("sensitivity.label")
          color: Qt.darker(Commons.Color.popups.text, 1.45)
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          font.bold: true
        }

        Row {
          width: parent.width
          spacing: Style.space(6)

          Button {
            width: (parent.width - parent.spacing * 2) / 3
            text: strings.t("sensitivity.low")
            bordered: true
            selected: root.config.sensitivity === "low"
            foreground: Commons.Color.popups.text
            onClicked: root.setCfg("sensitivity", "low")
          }

          Button {
            width: (parent.width - parent.spacing * 2) / 3
            text: strings.t("sensitivity.normal")
            bordered: true
            selected: root.config.sensitivity === "normal"
            foreground: Commons.Color.popups.text
            onClicked: root.setCfg("sensitivity", "normal")
          }

          Button {
            width: (parent.width - parent.spacing * 2) / 3
            text: strings.t("sensitivity.high")
            bordered: true
            selected: root.config.sensitivity === "high"
            foreground: Commons.Color.popups.text
            onClicked: root.setCfg("sensitivity", "high")
          }
        }
      }

      // Overlay lock duration slider
      Column {
        width: parent.width
        spacing: Style.space(2)

        Row {
          width: parent.width

          PlainText {
            id: lockLbl
            text: strings.t("overlay.lockDuration")
            color: Qt.darker(Commons.Color.popups.text, 1.45)
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            font.bold: true
          }

          Item {
            width: Math.max(0, parent.width - lockLbl.implicitWidth - lockVal.implicitWidth)
            height: 1
          }

          PlainText {
            id: lockVal
            text: strings.t("overlay.seconds").arg(Commons.I18n.formatNumber(Math.round(lockSlider.liveValue)))
            color: Commons.Color.popups.text
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            font.bold: true
          }
        }

        PanelSlider {
          id: lockSlider
          width: parent.width
          bar: root.bar
          minimum: 2
          maximum: 10
          step: 1
          integer: true
          value: Number(root.config.overlaySeconds || 4)
          onReleased: function(v) { root.setCfg("overlaySeconds", Math.round(v)) }
        }
      }

      // Charger-only toggle
      Toggle {
        width: parent.width
        label: strings.t("toggle.chargerOnly")
        description: strings.t("toggle.chargerOnlyDesc")
        checked: !!root.config.chargerOnly
        foreground: Commons.Color.popups.text
        titleSize: Style.font.bodySmall
        onClicked: root.setCfg("chargerOnly", !root.config.chargerOnly)
      }

      // Auto-pause on call toggle
      Toggle {
        width: parent.width
        label: strings.t("toggle.pauseOnCall")
        description: strings.t("toggle.pauseOnCallDesc")
        checked: !!root.config.pauseOnCall
        foreground: Commons.Color.popups.text
        titleSize: Style.font.bodySmall
        onClicked: root.setCfg("pauseOnCall", !root.config.pauseOnCall)
      }

      // Camera switcher row
      Row {
        width: parent.width
        spacing: Style.space(8)

        Column {
          width: parent.width - camBtn.width - parent.spacing
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.space(1)

          PlainText {
            text: strings.t("camera.label")
            color: Qt.darker(Commons.Color.popups.text, 1.45)
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            font.bold: true
          }

          PlainText {
            width: parent.width
            elide: Text.ElideRight
            text: root.activeCamera !== ""
              ? strings.t("camera.active").arg(Model.activeCameraLabel(root.cameras, root.activeCamera, root.activeCamera))
              : root.cameraChoiceLabel()
            color: Qt.darker(Commons.Color.popups.text, 1.5)
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
          }
        }

        Button {
          id: camBtn
          iconText: "\u{F0100}"
          text: root.cameraChoiceLabel()
          bordered: true
          foreground: Commons.Color.popups.text
          anchors.verticalCenter: parent.verticalCenter
          onClicked: root.cycleCamera()
        }
      }
    }
  }
}
