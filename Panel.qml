import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui

Item {
  id: root

  property var anchorItem: null
  property var host: null
  property var bar: null
  property bool opened: false

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // ── Settings (inline keys on this widget's entry in shell.json) ──────
  readonly property var categoryKeys: ["general", "anime", "people"]
  readonly property var purityKeys: ["sfw", "sketchy", "nsfw"]
  readonly property var rangeKeys: ["1d", "3d", "1w", "1M", "3M", "6M", "1y"]
  // Slider stops for the rotation interval, in minutes (1 min … 24 h).
  readonly property var intervalSteps: [1, 2, 5, 10, 15, 20, 30, 45, 60, 90, 120, 180, 240, 360, 480, 720, 1080, 1440]

  function setting(name, fallback) {
    return host && typeof host.setting === "function" ? host.setting(name, fallback) : fallback
  }

  // `omarchy bar set` stores plain values as strings, so accept "true" and
  // JSON- or comma-encoded lists as well.
  function settingBool(name, fallback) {
    var v = setting(name, fallback)
    return v === true || v === "true"
  }

  function settingList(name, fallback, allowed) {
    var v = setting(name, fallback)
    if (typeof v === "string") {
      try { v = JSON.parse(v) } catch (e) { v = v.split(",") }
    }
    if (!Array.isArray(v)) v = fallback
    var out = []
    for (let i = 0; i < allowed.length; i++)
      if (v.indexOf(allowed[i]) >= 0) out.push(allowed[i])
    return out.length > 0 ? out : fallback
  }

  readonly property bool autoEnabled: settingBool("enabled", true)
  readonly property var categories: settingList("categories", ["general"], categoryKeys)
  readonly property var purity: settingList("purity", ["sfw"], purityKeys)
  readonly property string range: {
    var r = String(setting("range", "1M"))
    return rangeKeys.indexOf(r) >= 0 ? r : "1M"
  }
  readonly property int intervalMinutes: {
    var n = Math.round(Number(setting("intervalMinutes", 60)))
    return isFinite(n) ? Math.max(1, Math.min(1440, n)) : 60
  }
  readonly property var keepDaysOptions: [1, 3, 7, 14, 30]
  readonly property bool pauseWhenAway: settingBool("pauseWhenAway", true)
  readonly property int awaySeconds: 300
  readonly property int keepDays: {
    var n = Math.round(Number(setting("keepDays", 7)))
    return keepDaysOptions.indexOf(n) >= 0 ? n : 7
  }

  function bits(selected, keys) {
    var s = ""
    for (let i = 0; i < keys.length; i++) s += selected.indexOf(keys[i]) >= 0 ? "1" : "0"
    return s
  }

  function saveSetting(key, value) {
    var result = IpcRegistry.call("shell", "setBarWidget", ["edwin.wallhaven", key, JSON.stringify(value), "{}"])
    if (!result.ran || result.output !== "ok")
      root.errorText = strings.t("error.saveSetting").arg(result.ran ? result.output : "shell")
  }

  // Toggles one value of a multi-choice setting; the last one stays on.
  function toggleChoice(key, current, keys, value) {
    var next = []
    for (let i = 0; i < keys.length; i++) {
      let on = current.indexOf(keys[i]) >= 0
      if (keys[i] === value) on = !on
      if (on) next.push(keys[i])
    }
    if (next.length === 0) return
    saveSetting(key, next)
  }

  function nearestStep(minutes) {
    var best = 0
    for (let i = 1; i < intervalSteps.length; i++)
      if (Math.abs(intervalSteps[i] - minutes) < Math.abs(intervalSteps[best] - minutes)) best = i
    return best
  }

  // ── Paths ────────────────────────────────────────────────────────────
  readonly property string helperPath: decodeURIComponent(String(Qt.resolvedUrl("wallhaven-fetch")).replace(/^file:\/\//, ""))
  readonly property string stateDir: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")) + "/omarchy-wallhaven"
  readonly property string dataDir: (Quickshell.env("XDG_DATA_HOME") || (Quickshell.env("HOME") + "/.local/share")) + "/omarchy-wallhaven"

  // ── State ────────────────────────────────────────────────────────────
  property var current: null          // last wallpaper set by the helper
  property string errorText: ""
  property real lastFailMs: 0
  property real nowMs: Date.now()
  property bool hasKey: false
  readonly property bool busy: nextProc.running

  readonly property real lastChangeMs: current ? current.time * 1000 : 0
  readonly property real dueMs: lastChangeMs + intervalMinutes * 60000
  property bool offline: false
  readonly property real retryDelayMs: offline ? 60000 : Math.min(intervalMinutes, 5) * 60000

  // ── Presence ─────────────────────────────────────────────────────────
  // Changes only happen while someone is at the computer: never while the
  // session is locked (which also covers waking from suspend/hibernate,
  // since Omarchy locks before sleeping), and, unless turned off, not after
  // `awaySeconds` without input. Nothing runs at all while suspended.
  property bool locked: false

  // Asks whichever lock plugin is active (omarchy.lock or a clone of it).
  function refreshLocked() {
    var r = IpcRegistry.call("lock", "isLocked", [])
    root.locked = r.ran === true && r.output === "true"
  }

  IdleMonitor {
    id: idleMonitor
    enabled: root.pauseWhenAway
    timeout: root.awaySeconds
    respectInhibitors: true
  }

  readonly property bool away: pauseWhenAway && idleMonitor.isIdle

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color muted: Util.alpha(foreground, 0.72)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  function formatInterval(minutes) {
    if (minutes < 60) return strings.tn("unit.minutes", minutes).arg(Commons.I18n.formatNumber(minutes))
    var h = Math.floor(minutes / 60)
    var m = minutes % 60
    if (m === 0) return strings.tn("unit.hours", h).arg(Commons.I18n.formatNumber(h))
    return strings.t("unit.hoursMinutes").arg(Commons.I18n.formatNumber(h)).arg(Commons.I18n.formatNumber(m))
  }

  readonly property string countdownText: {
    var left = dueMs - nowMs
    if (left < 60000) return strings.t("status.soon")
    return strings.t("status.nextIn").arg(formatInterval(Math.ceil(left / 60000)))
  }

  readonly property bool overdue: nowMs >= dueMs

  readonly property string statusText: busy ? strings.t("status.fetching")
    : errorText !== "" ? strings.t("status.error")
    : !autoEnabled ? strings.t("status.paused")
    : offline ? strings.t("status.offline")
    : overdue && locked ? strings.t("status.waitLocked")
    : overdue && away ? strings.t("status.waitAway")
    : countdownText

  // ── Current wallpaper (written by the helper) ────────────────────────
  function parseCurrent(text) {
    try {
      let c = JSON.parse(String(text).slice(0, 4096))
      if (!c || !/^[a-z0-9]{4,12}$/.test(c.id)) return null
      let file = String(c.file)
      if (file.indexOf(root.dataDir + "/wallhaven-") !== 0 || !/^[^\n]*\.(jpg|png)$/.test(file)) return null
      return {
        id: c.id,
        file: file,
        resolution: /^[0-9]{2,5}x[0-9]{2,5}$/.test(c.resolution) ? c.resolution : "",
        category: root.categoryKeys.indexOf(c.category) >= 0 ? c.category : "",
        purity: root.purityKeys.indexOf(c.purity) >= 0 ? c.purity : "",
        time: Math.max(0, Number(c.time) || 0)
      }
    } catch (e) {
      return null
    }
  }

  FileView {
    id: currentFile
    path: root.stateDir + "/current.json"
    printErrors: false
    blockLoading: true
    watchChanges: true
    onFileChanged: reload()
    onLoaded: root.current = root.parseCurrent(text())
  }

  // ── Rotation ─────────────────────────────────────────────────────────
  // A coarse tick rather than a one-shot timer, so suspend/resume and
  // shell restarts pick up an overdue change on their own.
  Timer {
    interval: 15000
    running: true
    repeat: true
    onTriggered: {
      root.nowMs = Date.now()
      root.maybeRotate()
    }
  }

  // Keeps the countdown live while the panel is visible.
  Timer {
    interval: 1000
    running: root.opened
    repeat: true
    triggeredOnStart: true
    onTriggered: root.nowMs = Date.now()
  }

  function maybeRotate() {
    root.refreshLocked()
    if (!root.autoEnabled || root.busy || root.locked || root.away) return
    if (root.lastFailMs > 0 && root.nowMs - root.lastFailMs < root.retryDelayMs) return
    if (root.nowMs >= root.dueMs) root.next()
  }

  function next() {
    if (nextProc.running) return
    root.errorText = ""
    nextProc.command = ["/usr/bin/timeout", "180", "/usr/bin/bash", root.helperPath, "next",
      root.bits(root.categories, root.categoryKeys), root.bits(root.purity, root.purityKeys), root.range]
    nextProc.running = true
  }

  function finishNext(exitCode) {
    root.nowMs = Date.now()
    if (exitCode === 0) {
      root.lastFailMs = 0
      root.offline = false
      let c = root.parseCurrent(String(nextOut.text || "").trim())
      if (c) root.current = c
      Qt.callLater(function() { root.clean(root.keepDays) })
      return
    }
    // curl may print its own message first, so match on any line.
    var m = /^error:([a-z-]+)/m.exec(String(nextErr.text || ""))
    var code = exitCode === 124 ? "timeout" : (m ? m[1] : "unknown")
    // Another bar (other monitor) is already fetching; its result arrives
    // through current.json.
    if (code === "busy") return
    // No network: not an error, just wait and check again every minute.
    root.offline = code === "offline"
    if (root.offline) {
      root.lastFailMs = root.nowMs
      return
    }
    var known = ["nsfw-needs-key", "network", "no-results", "download", "bad-image", "bad-response", "set-background", "timeout"]
    root.errorText = strings.t("error." + (known.indexOf(code) >= 0 ? code : "unknown"))
    root.lastFailMs = root.nowMs
  }

  Process {
    id: nextProc
    stdout: StdioCollector { id: nextOut }
    stderr: StdioCollector { id: nextErr }
    onExited: function(exitCode) { root.finishNext(exitCode) }
  }

  // ── API key (stored by the helper in a 0600 file, never in shell.json) ─
  Process {
    id: hasKeyProc
    command: ["/usr/bin/bash", root.helperPath, "has-key"]
    onExited: function(exitCode) { root.hasKey = exitCode === 0 }
  }

  Process {
    id: setKeyProc
    property string secret: ""
    command: ["/usr/bin/timeout", "15", "/usr/bin/bash", root.helperPath, "set-key"]
    stdinEnabled: true
    onStarted: {
      write(secret + "\n")
      secret = ""
    }
    onExited: function(exitCode) {
      if (exitCode !== 0) root.errorText = strings.t("error.bad-key")
      else {
        root.errorText = ""
        root.lastFailMs = 0
      }
      hasKeyProc.running = true
    }
  }

  function saveKey(value) {
    if (setKeyProc.running) return
    setKeyProc.secret = String(value).trim().slice(0, 256)
    setKeyProc.running = true
    keyField.text = ""
  }

  Component.onCompleted: hasKeyProc.running = true

  // ── Download cleanup ─────────────────────────────────────────────────
  // Hourly, and right after each new wallpaper: delete downloads not on
  // screen for `keepDays` days. `days` 0 clears everything but the current one.
  property var storage: null          // { count, bytes } left on disk

  function clean(days) {
    if (cleanProc.running) return
    cleanProc.command = ["/usr/bin/timeout", "90", "/usr/bin/bash", root.helperPath, "clean", String(days)]
    cleanProc.running = true
  }

  Process {
    id: cleanProc
    stdout: StdioCollector { id: cleanOut }
    onExited: function(exitCode) {
      if (exitCode !== 0) return
      try {
        let s = JSON.parse(String(cleanOut.text || "").trim().slice(0, 256))
        root.storage = { count: Math.max(0, Number(s.count) || 0), bytes: Math.max(0, Number(s.bytes) || 0) }
      } catch (e) {}
    }
  }

  Timer {
    interval: 3600000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.clean(root.keepDays)
  }

  onKeepDaysChanged: clean(keepDays)

  readonly property string storageText: {
    if (!storage) return strings.t("storage.hint")
    var mb = storage.bytes / (1024 * 1024)
    return strings.tn("storage.summary", storage.count)
      .arg(Commons.I18n.formatNumber(storage.count))
      .arg(Commons.I18n.formatNumber(mb, mb < 10 ? 1 : 0))
  }

  // ── Panel control ────────────────────────────────────────────────────
  function open() {
    root.opened = true
    root.nowMs = Date.now()
    Qt.callLater(function() { if (root.opened) panelKeys.forceActiveFocus() })
  }

  function close() {
    root.opened = false
    keyField.text = ""
  }

  function toggle() {
    if (root.opened) root.close()
    else root.open()
  }

  // ── UI ───────────────────────────────────────────────────────────────
  component PlainText: Text {
    textFormat: Text.PlainText
    color: root.foreground
    font.family: root.fontFamily
    font.pixelSize: Style.font.body
  }

  // Label and description on the left, the control (children) on the right.
  component SettingRow: Item {
    id: settingRow
    property string label: ""
    property string description: ""
    default property alias control: settingControl.data

    width: parent ? parent.width : 0
    implicitHeight: Math.max(settingText.implicitHeight, settingControl.implicitHeight) + Style.space(10)

    Column {
      id: settingText
      anchors.left: parent.left
      anchors.leftMargin: Style.space(4)
      anchors.right: settingControl.left
      anchors.rightMargin: Style.space(10)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(1)

      PlainText {
        width: parent.width
        text: settingRow.label
        font.pixelSize: Style.font.subtitle
        elide: Text.ElideRight
      }
      PlainText {
        width: parent.width
        visible: text !== ""
        text: settingRow.description
        color: root.muted
        font.pixelSize: Style.font.caption
        wrapMode: Text.WordWrap
      }
    }

    Row {
      id: settingControl
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(4)
    }
  }

  KeyboardPanel {
    id: popupPanel
    anchorItem: root.anchorItem
    owner: root.host || root
    bar: root.bar
    open: root.opened
    focusTarget: panelKeys
    contentWidth: popupPanel.fittedContentWidth(Style.space(460))
    contentHeight: popupPanel.fittedContentHeight(column.implicitHeight)

    Flickable {
      id: panelScroll
      anchors.fill: parent
      contentWidth: width
      contentHeight: column.implicitHeight
      clip: true
      boundsBehavior: Flickable.StopAtBounds

      Controls.ScrollBar.vertical: Controls.ScrollBar {
        policy: panelScroll.contentHeight > panelScroll.height ? Controls.ScrollBar.AsNeeded : Controls.ScrollBar.AlwaysOff
      }

      Column {
        id: column
        width: panelScroll.width - (panelScroll.contentHeight > panelScroll.height ? Style.space(10) : 0)
        spacing: Style.space(10)

      Item {
        id: panelKeys
        width: 0
        height: 0
        Keys.onPressed: function(event) {
          if (event.key === Qt.Key_Escape) {
            root.close()
            event.accepted = true
          } else if (event.key === Qt.Key_N || event.key === Qt.Key_Space) {
            root.next()
            event.accepted = true
            }
          }
        }
      }

      PanelHero {
        width: parent.width
        title: strings.t("title")
        meta: root.statusText
        foreground: root.foreground
        fontFamily: root.fontFamily
        iconComponent: Component {
          Text {
            textFormat: Text.PlainText
            text: "󰸉"
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.display
          }
        }
        trailingControl: Component {
          Row {
            spacing: Style.space(2)

            PanelActionButton {
              iconText: "󰑐"
              tooltipText: strings.t("action.next")
              foreground: root.foreground
              enabled: !root.busy
              onClicked: root.next()
            }

            PanelActionButton {
              visible: root.current !== null
              iconText: "\uf08e"
              tooltipText: strings.t("action.open")
              foreground: root.foreground
              onClicked: {
                Qt.openUrlExternally("https://wallhaven.cc/w/" + root.current.id)
                root.close()
              }
            }
          }
        }
      }

      // ── Current wallpaper ──
      Rectangle {
        width: parent.width
        implicitHeight: Math.round(width * 9 / 16)
        height: implicitHeight
        radius: Style.cornerRadius
        color: Util.alpha(root.foreground, 0.06)
        clip: true

        SizedImage {
          anchors.fill: parent
          crop: true
          url: root.current ? "file://" + root.current.file : ""
          visible: root.current !== null
        }

        PlainText {
          anchors.centerIn: parent
          visible: root.current === null
          text: root.busy ? strings.t("status.fetching") : strings.t("preview.none")
          color: root.muted
        }

        Rectangle {
          anchors.fill: parent
          visible: root.busy && root.current !== null
          color: Util.alpha(Commons.Color.popups.background, 0.55)
          PlainText {
            anchors.centerIn: parent
            text: strings.t("status.fetching")
          }
        }
      }

      PlainText {
        width: parent.width
        visible: root.current !== null
        horizontalAlignment: Text.AlignHCenter
        color: root.muted
        font.pixelSize: Style.font.caption
        elide: Text.ElideRight
        text: root.current
          ? [root.current.id, root.current.resolution,
             root.current.category !== "" ? strings.t("category." + root.current.category) : "",
             root.current.purity !== "" ? strings.t("purity." + root.current.purity) : ""]
              .filter(function(s) { return s !== "" }).join("  ·  ")
          : ""
      }

      PlainText {
        width: parent.width
        visible: root.errorText !== ""
        text: root.errorText
        color: Commons.Color.urgent
        wrapMode: Text.WordWrap
      }

      // ── Rotation ──
      PanelSectionHeader {
        width: parent.width
        text: strings.t("section.rotation")
        foreground: root.foreground
        fontFamily: root.fontFamily
      }

      SettingRow {
        label: strings.t("setting.enabled")
        description: strings.t("setting.enabledHint")

        ToggleSwitch {
          checked: root.autoEnabled
          foreground: root.foreground
          onToggled: root.saveSetting("enabled", !root.autoEnabled)
        }
      }

      SettingRow {
        label: strings.t("setting.pauseWhenAway")
        description: strings.t("setting.pauseWhenAwayHint")
        opacity: root.autoEnabled ? 1 : 0.5

        ToggleSwitch {
          checked: root.pauseWhenAway
          foreground: root.foreground
          onToggled: root.saveSetting("pauseWhenAway", !root.pauseWhenAway)
        }
      }

      Column {
        width: parent.width
        spacing: Style.space(6)
        opacity: root.autoEnabled ? 1 : 0.5

        Item {
          width: parent.width
          implicitHeight: intervalLabel.implicitHeight

          PlainText {
            id: intervalLabel
            anchors.left: parent.left
            anchors.leftMargin: Style.space(4)
            text: strings.t("setting.interval")
            font.pixelSize: Style.font.subtitle
          }
          PlainText {
            anchors.right: parent.right
            anchors.baseline: intervalLabel.baseline
            text: root.formatInterval(root.intervalSteps[Math.round(intervalSlider.liveValue)] || root.intervalMinutes)
            color: root.muted
          }
        }

        PanelSlider {
          id: intervalSlider
          width: parent.width
          bar: root.bar
          minimum: 0
          maximum: root.intervalSteps.length - 1
          step: 1
          integer: true
          value: root.nearestStep(root.intervalMinutes)
          onReleased: function(v) {
            var minutes = root.intervalSteps[Math.max(0, Math.min(root.intervalSteps.length - 1, Math.round(v)))]
            if (minutes !== root.intervalMinutes) root.saveSetting("intervalMinutes", minutes)
          }
        }
      }

      // ── Filters ──
      PanelSectionHeader {
        width: parent.width
        text: strings.t("section.filters")
        foreground: root.foreground
        fontFamily: root.fontFamily
      }

      SettingRow {
        label: strings.t("setting.categories")

        Repeater {
          model: root.categoryKeys
          Button {
            required property string modelData
            text: strings.t("category." + modelData)
            selected: root.categories.indexOf(modelData) >= 0
            bordered: true
            foreground: root.foreground
            fontFamily: root.fontFamily
            onClicked: root.toggleChoice("categories", root.categories, root.categoryKeys, modelData)
          }
        }
      }

      SettingRow {
        label: strings.t("setting.purity")
        description: root.purity.indexOf("nsfw") >= 0 && !root.hasKey ? strings.t("setting.purityNeedsKey") : ""

        Repeater {
          model: root.purityKeys
          Button {
            required property string modelData
            text: strings.t("purity." + modelData)
            selected: root.purity.indexOf(modelData) >= 0
            bordered: true
            foreground: root.foreground
            fontFamily: root.fontFamily
            onClicked: root.toggleChoice("purity", root.purity, root.purityKeys, modelData)
          }
        }
      }

      SettingRow {
        label: strings.t("setting.range")
        description: strings.t("setting.rangeHint")

        Dropdown {
          width: Style.spacing.dropdownWidth
          showLabel: false
          fontFamily: root.fontFamily
          foreground: root.foreground
          value: root.range
          options: root.rangeKeys.map(function(k) { return { value: k, label: strings.t("range." + k) } })
          onChanged: function(v) { if (v !== root.range) root.saveSetting("range", v) }
        }
      }

      // ── Downloads ──
      PanelSectionHeader {
        width: parent.width
        text: strings.t("section.downloads")
        foreground: root.foreground
        fontFamily: root.fontFamily
      }

      SettingRow {
        label: strings.t("setting.keepDays")
        description: root.storageText

        Dropdown {
          width: Style.spacing.dropdownWidth
          showLabel: false
          fontFamily: root.fontFamily
          foreground: root.foreground
          value: String(root.keepDays)
          options: root.keepDaysOptions.map(function(d) {
            return { value: String(d), label: strings.tn("keep.days", d).arg(Commons.I18n.formatNumber(d)) }
          })
          onChanged: function(v) { if (Number(v) !== root.keepDays) root.saveSetting("keepDays", Number(v)) }
        }
      }

      SettingRow {
        label: strings.t("setting.clear")
        description: strings.t("setting.clearHint")

        Button {
          text: strings.t("action.clear")
          bordered: true
          enabled: !cleanProc.running && !root.busy && root.storage !== null && root.storage.count > 1
          foreground: root.foreground
          fontFamily: root.fontFamily
          onClicked: root.clean(0)
        }
      }

      // ── API key ──
      PanelSectionHeader {
        width: parent.width
        text: strings.t("section.account")
        foreground: root.foreground
        fontFamily: root.fontFamily
      }

      PlainText {
        width: parent.width
        leftPadding: Style.space(4)
        rightPadding: Style.space(4)
        text: root.hasKey ? strings.t("key.saved") : strings.t("key.hint")
        color: root.muted
        font.pixelSize: Style.font.caption
        wrapMode: Text.WordWrap
      }

      RowLayout {
        width: parent.width
        spacing: Style.space(6)

        TextField {
          id: keyField
          Layout.fillWidth: true
          password: true
          foreground: root.foreground
          placeholderText: root.hasKey ? strings.t("key.replace") : strings.t("key.placeholder")
          onAccepted: if (text.trim() !== "") root.saveKey(text)
          Keys.onEscapePressed: root.close()
        }

        Button {
          text: strings.t("key.save")
          bordered: true
          enabled: keyField.text.trim() !== "" && !setKeyProc.running
          foreground: root.foreground
          fontFamily: root.fontFamily
          onClicked: root.saveKey(keyField.text)
        }

        PanelActionButton {
          visible: root.hasKey
          iconText: "\uf1f8"
          tooltipText: strings.t("key.remove")
          foreground: root.foreground
          hoverColor: Commons.Color.urgent
          enabled: !setKeyProc.running
          onClicked: root.saveKey("")
        }
      }
    }
  }
}
