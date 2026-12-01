import QtQuick
import QtQuick.Controls as QQC
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Bar icon and panel for omarchy-webapp-switchboard.
//
// The panel lists every Omarchy web app with two dropdowns: the browser it
// opens in and the browser profile. A change runs `omarchy-webapp-switchboard
// set` (argv, never a shell line), which backs the desktop file up, rewrites
// only Exec= and StartupWMClass=, and records the choice in
// ~/.config/omarchy/webapp-switchboard.json. When a reinstall has undone a
// setting the icon lights up and the panel offers Reapply.
Panel {
  id: root
  moduleName: "herremig.webapp-switchboard"
  ipcTarget: "herremig.webapp-switchboard"
  manageIpc: false

  readonly property string cli: Qt.resolvedUrl("bin/omarchy-webapp-switchboard").toString().replace(/^file:\/\//, "")
  readonly property int refreshMinutes: Math.max(5, Number(setting("refreshIntervalMin", 30)) || 30)

  property bool loading: false
  property bool busy: false
  property bool failed: false
  property string errorText: ""
  property var apps: []
  property var browsers: []
  property string defaultBrowser: ""
  property string defaultBrowserName: ""
  property int openPopups: 0
  property string _stdout: ""

  readonly property int driftCount: apps.filter(function(a) { return a.status === "drift" }).length
  readonly property int customCount: apps.filter(function(a) { return a.browser !== "" || a.profile !== "" }).length

  readonly property color fg: root.bar ? root.bar.foreground : Commons.Color.foreground
  readonly property color muted: Qt.darker(fg, 1.4)
  readonly property string fontFamily: root.bar ? root.bar.fontFamily : Style.font.family

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // ---------------------------------------------------------------- data

  function refresh() {
    if (listProc.running) return
    root.loading = true
    listProc.running = true
  }

  function clip(value, max) {
    return String(value === undefined || value === null ? "" : value).slice(0, max)
  }

  // The JSON is local, but it carries names and URLs from desktop files and
  // profile names from the browser, so bound and check everything.
  function parse(text) {
    var data
    try {
      data = JSON.parse(String(text).slice(0, 1048576))
    } catch (err) {
      root.failed = true
      return
    }
    var idOk = function(v) { return /^[A-Za-z0-9][A-Za-z0-9._-]*\.desktop$/.test(v) }
    var profOk = function(v) { return /^[A-Za-z0-9][A-Za-z0-9 _.-]{0,63}$/.test(v) }

    var list = Array.isArray(data.apps) ? data.apps.slice(0, 200) : []
    var cleanApps = []
    for (var i = 0; i < list.length; i++) {
      var a = list[i] || {}
      var name = root.clip(a.name, 120)
      if (name === "") continue
      var browser = root.clip(a.browser, 80)
      var profile = root.clip(a.profile, 64)
      cleanApps.push({
        name: name,
        displayName: root.clip(a.displayName || a.name, 120),
        url: root.clip(a.url, 300),
        kind: a.kind === "handler" ? "handler" : "url",
        desktopId: /^[^\/\x00-\x1f]{1,200}\.desktop$/.test(String(a.desktopId)) ? String(a.desktopId) : "",
        browser: idOk(browser) ? browser : "",
        browserName: root.clip(a.browserName, 60),
        profile: profOk(profile) ? profile : "",
        profileName: root.clip(a.profileName, 80),
        status: ["", "drift", "unmanaged", "unsupported"].indexOf(a.status) >= 0 ? a.status : "",
        error: root.clip(a.error, 200)
      })
    }

    var blist = Array.isArray(data.browsers) ? data.browsers.slice(0, 20) : []
    var cleanBrowsers = []
    for (var j = 0; j < blist.length; j++) {
      var b = blist[j] || {}
      var id = root.clip(b.id, 80)
      if (!idOk(id)) continue
      var profs = Array.isArray(b.profiles) ? b.profiles.slice(0, 50) : []
      cleanBrowsers.push({
        id: id,
        name: root.clip(b.name, 60),
        profiles: profs.filter(function(p) { return p && profOk(root.clip(p.dir, 64)) })
                       .map(function(p) { return { dir: root.clip(p.dir, 64), name: root.clip(p.name, 80) } })
      })
    }

    root.defaultBrowser = idOk(root.clip(data.defaultBrowser, 80)) ? root.clip(data.defaultBrowser, 80) : ""
    root.defaultBrowserName = root.clip(data.defaultBrowserName, 60)
    root.browsers = cleanBrowsers
    // Rebuilding the rows destroys any open dropdown with them.
    root.openPopups = 0
    root.apps = cleanApps
    root.failed = false
  }

  function browserById(id) {
    for (var i = 0; i < root.browsers.length; i++)
      if (root.browsers[i].id === id) return root.browsers[i]
    return null
  }

  function browserOptions() {
    var opts = [{ value: "", label: strings.t("browser.default") }]
    for (var i = 0; i < root.browsers.length; i++)
      opts.push({ value: root.browsers[i].id, label: root.browsers[i].name })
    return opts
  }

  function profileOptions(browserId) {
    var b = root.browserById(browserId || root.defaultBrowser)
    var opts = [{ value: "", label: strings.t("profile.none") }]
    if (!b) return opts
    for (var i = 0; i < b.profiles.length; i++) {
      var p = b.profiles[i]
      opts.push({ value: p.dir, label: p.name === p.dir ? p.dir : strings.t("profile.label").arg(p.name).arg(p.dir) })
    }
    return opts
  }

  function hasProfile(browserId, dir) {
    var b = root.browserById(browserId || root.defaultBrowser)
    if (!b) return false
    for (var i = 0; i < b.profiles.length; i++)
      if (b.profiles[i].dir === dir) return true
    return false
  }

  // ---------------------------------------------------------------- actions

  function run(args) {
    if (root.busy) return
    root.busy = true
    root.errorText = ""
    actionProc.command = [root.cli].concat(args)
    actionProc.running = true
  }

  function setBrowser(app, browserId) {
    if (browserId === app.browser) return
    // Keep the profile when the new browser has one of that name.
    var profile = app.profile && root.hasProfile(browserId, app.profile) ? app.profile : "none"
    root.run(["set", app.name, "--browser", browserId || "default", "--profile", profile])
  }

  function setProfile(app, dir) {
    if (dir === app.profile) return
    root.run(["set", app.name, "--profile", dir || "none"])
  }

  function reapply() { root.run(["reapply"]) }

  // Open the app the way the shell's launcher does: gtk-launch resolves the
  // entry (ids with spaces included) inside a uwsm scope. An argv list, so the
  // name never passes through a shell.
  function launch(app) {
    if (!app.desktopId) return
    root.close()
    Quickshell.execDetached(["uwsm-app", "--", "gtk-launch", app.desktopId])
  }

  ShellIpc {
    target: "herremig.webapp-switchboard"

    function open(): void { root.open() }
    function close(): void { root.close() }
    function toggle(): void { root.toggle() }
    function refresh(): void { root.refresh() }
  }

  onOpenedChanged: if (opened) refresh()

  Process {
    id: listProc
    command: [root.cli, "list", "--json"]
    stdout: StdioCollector { id: listStdout; waitForEnd: true; onStreamFinished: root._stdout = text }
    onExited: function(exitCode) {
      root.loading = false
      if (exitCode === 0) root.parse(listStdout.text || root._stdout)
      else root.failed = true
    }
  }

  Process {
    id: actionProc
    stderr: StdioCollector { id: actionStderr; waitForEnd: true }
    onExited: function(exitCode) {
      root.busy = false
      if (exitCode !== 0) {
        var msg = String(actionStderr.text || "").trim().split("\n").pop()
        root.errorText = root.clip(msg.replace(/^omarchy-webapp-switchboard: /, ""), 300) || strings.t("status.failed")
      }
      root.refresh()
    }
  }

  Timer {
    interval: root.refreshMinutes * 60000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  // ---------------------------------------------------------------- bar icon

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: String.fromCodePoint(0xF0339) // nf-md-link_variant
    slotSize: Style.bar.statusSlot
    active: root.driftCount > 0
    dimmed: root.driftCount === 0 && !root.opened
    tooltipText: root.opened ? "" : root.statusLine()
    onPressed: function(mouseButton) { root.toggle() }
  }

  function statusLine() {
    if (root.failed) return strings.t("status.failed")
    if (root.driftCount > 0)
      return strings.tn("status.drift", root.driftCount).arg(Commons.I18n.formatNumber(root.driftCount))
    return strings.tn("status.apps", root.apps.length).arg(Commons.I18n.formatNumber(root.apps.length))
        + "  ·  " + strings.tn("status.custom", root.customCount).arg(Commons.I18n.formatNumber(root.customCount))
  }

  // ---------------------------------------------------------------- panel

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(670))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: PanelKeyCatcher {
      anchors.fill: parent
      implicitHeight: column.implicitHeight
      blocked: root.openPopups > 0
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) { if (t === "r") root.refresh() }

      Column {
        id: column
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Style.space(12)

        // ---- Hero
        Item {
          width: parent.width
          implicitHeight: Math.max(heroIcon.implicitHeight, heroText.implicitHeight)

          PlainText {
            id: heroIcon
            text: String.fromCodePoint(0xF0339)
            color: root.driftCount > 0 ? Commons.Color.urgent : Commons.Color.accent
            font.pixelSize: Style.font.display
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
          }

          Column {
            id: heroText
            anchors.left: heroIcon.right
            anchors.leftMargin: Style.space(12)
            anchors.right: refreshButton.left
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)

            PlainText {
              width: parent.width
              text: strings.t("panel.title")
              font.pixelSize: Style.font.title
              font.bold: true
              elide: Text.ElideRight
            }
            PlainText {
              width: parent.width
              text: root.busy ? strings.t("status.applying") : root.statusLine()
              color: root.muted
              font.pixelSize: Style.font.caption
              elide: Text.ElideRight
            }
          }

          PanelActionButton {
            id: refreshButton
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            iconText: String.fromCodePoint(0xF0450) // nf-md-refresh
            tooltipText: strings.t("action.refresh")
            foreground: root.fg
            fontFamily: root.fontFamily
            enabled: !root.loading && !root.busy
            opacity: enabled ? 1 : 0.5
            onClicked: root.refresh()
          }
        }

        // ---- Column headings
        Item {
          width: parent.width
          implicitHeight: headApp.implicitHeight
          visible: root.apps.length > 0

          PanelSectionHeader {
            id: headApp
            anchors.left: parent.left
            text: strings.t("column.app").toUpperCase()
            foreground: root.fg
            fontFamily: root.fontFamily
          }
          PanelSectionHeader {
            x: listColumn.width - Style.space(176) - Style.space(8) - Style.space(176)
            text: strings.t("column.browserDefault").arg(root.defaultBrowserName || "Chromium").toUpperCase()
            foreground: root.fg
            fontFamily: root.fontFamily
          }
          PanelSectionHeader {
            x: listColumn.width - Style.space(176)
            text: strings.t("column.profile").toUpperCase()
            foreground: root.fg
            fontFamily: root.fontFamily
          }
        }

        // ---- Apps
        Flickable {
          id: list
          width: parent.width
          height: Math.min(listColumn.implicitHeight, Style.space(460))
          visible: root.apps.length > 0
          contentHeight: listColumn.implicitHeight
          clip: true
          interactive: root.openPopups === 0
          boundsBehavior: Flickable.StopAtBounds
          flickableDirection: Flickable.VerticalFlick
          QQC.ScrollBar.vertical: QQC.ScrollBar { policy: QQC.ScrollBar.AsNeeded }

          Column {
            id: listColumn
            width: list.width - (list.contentHeight > list.height ? Style.space(10) : 0)
            spacing: Style.space(4)

            Repeater {
              model: root.apps
              AppRow {
                required property var modelData
                app: modelData
                width: listColumn.width
              }
            }
          }
        }

        PlainText {
          visible: root.apps.length === 0 && !root.loading
          width: parent.width
          text: root.failed ? strings.t("status.failed") : strings.t("empty")
          color: root.muted
          wrapMode: Text.Wrap
        }

        PlainText {
          visible: root.errorText !== ""
          width: parent.width
          text: root.errorText
          color: Commons.Color.urgent
          font.pixelSize: Style.font.caption
          wrapMode: Text.Wrap
        }

        PanelSeparator { width: parent.width; foreground: root.fg }

        // ---- Footer
        Item {
          width: parent.width
          implicitHeight: Math.max(footerNote.implicitHeight, reapplyButton.implicitHeight)

          PlainText {
            id: footerNote
            anchors.left: parent.left
            anchors.right: reapplyButton.visible ? reapplyButton.left : parent.right
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            text: root.driftCount > 0 ? strings.t("footer.drift") : strings.t("footer.note")
            color: root.muted
            font.pixelSize: Style.font.caption
            wrapMode: Text.Wrap
          }

          Button {
            id: reapplyButton
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            visible: root.driftCount > 0
            enabled: !root.busy
            opacity: enabled ? 1 : 0.5
            text: strings.tn("action.reapply", root.driftCount).arg(Commons.I18n.formatNumber(root.driftCount))
            iconText: String.fromCodePoint(0xF0450)
            foreground: root.fg
            accent: Commons.Color.accent
            fontFamily: root.fontFamily
            bordered: true
            active: true
            onClicked: root.reapply()
          }
        }
      }
    }
  }

  // ---------------------------------------------------------------- components

  component PlainText: Text {
    textFormat: Text.PlainText
    color: root.fg
    font.family: root.fontFamily
    font.pixelSize: Style.font.body
  }

  component AppRow: Rectangle {
    id: row
    property var app: ({})
    readonly property bool unsupported: app.status === "unsupported"
    readonly property color tint: app.status === "drift" ? Commons.Color.urgent : Commons.Color.accent

    implicitHeight: Math.max(rowText.implicitHeight, browserBox.implicitHeight) + Style.space(10)
    radius: Style.cornerRadius > 0 ? Style.space(6) : 0
    color: rowHover.hovered ? Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.05) : "transparent"
    border.width: app.status === "drift" ? 1 : 0
    border.color: Qt.rgba(tint.r, tint.g, tint.b, 0.5)

    HoverHandler { id: rowHover }

    Column {
      id: rowText
      anchors.left: parent.left
      anchors.leftMargin: Style.space(8)
      anchors.right: browserBox.left
      anchors.rightMargin: Style.space(10)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(1)

      Item {
        width: parent.width
        implicitHeight: nameText.implicitHeight

        PlainText {
          id: nameText
          width: Math.min(implicitWidth, parent.width - openGlyph.width - Style.space(6))
          text: row.app.displayName
          color: launchMouse.containsMouse ? Commons.Color.accent : root.fg
          font.bold: true
          font.underline: launchMouse.containsMouse
          elide: Text.ElideRight
        }
        PlainText {
          id: openGlyph
          anchors.left: nameText.right
          anchors.leftMargin: Style.space(6)
          anchors.verticalCenter: nameText.verticalCenter
          visible: launchMouse.containsMouse
          text: String.fromCodePoint(0xF03CC) // nf-md-open_in_new
          color: Commons.Color.accent
          font.pixelSize: Style.font.caption
        }
      }
      PlainText {
        width: parent.width
        text: row.app.status === "drift" ? strings.t("row.drift")
            : row.unsupported ? strings.t("row.unsupported").arg(row.app.error)
            : row.app.kind === "handler" ? strings.t("row.handler").arg(row.app.url)
            : row.app.url
        color: row.app.status === "drift" || row.unsupported ? Commons.Color.urgent : root.muted
        font.pixelSize: Style.font.caption
        elide: Text.ElideMiddle
      }
    }

    MouseArea {
      id: launchMouse
      anchors.fill: rowText
      enabled: row.app.desktopId !== ""
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: root.launch(row.app)
    }

    Dropdown {
      id: browserBox
      anchors.right: profileBox.left
      anchors.rightMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      width: Style.space(176)
      showLabel: false
      enabled: !root.busy && !row.unsupported
      opacity: enabled ? 1 : 0.5
      fontFamily: root.fontFamily
      options: root.browserOptions()
      value: row.app.browser
      onPopupOpenChanged: root.openPopups = Math.max(0, root.openPopups + (popupOpen ? 1 : -1))
      onChanged: function(v) { root.setBrowser(row.app, v) }
    }

    Dropdown {
      id: profileBox
      anchors.right: parent.right
      anchors.rightMargin: Style.space(4)
      anchors.verticalCenter: parent.verticalCenter
      width: Style.space(172)
      showLabel: false
      enabled: !root.busy && !row.unsupported
      opacity: enabled ? 1 : 0.5
      fontFamily: root.fontFamily
      options: root.profileOptions(row.app.browser)
      value: row.app.profile
      onPopupOpenChanged: root.openPopups = Math.max(0, root.openPopups + (popupOpen ? 1 : -1))
      onChanged: function(v) { root.setProfile(row.app, v) }
    }
  }
}
