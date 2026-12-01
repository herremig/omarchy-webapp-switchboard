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
//
// Typing filters the list; Up/Down and Enter open an app. Each profile gets a
// colour from the current theme's palette, and each app shows the Omarchy key
// bindings that open it.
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
  property bool bindingsEnabled: false
  property int openPopups: 0
  property string _stdout: ""

  // Search and keyboard selection.
  property string query: ""
  property string profileFilter: ""
  property int selected: 0
  property Item searchField: null

  // Theme palette, read from the current theme's colors.toml.
  property var themePalette: []

  readonly property int driftCount: apps.filter(function(a) { return a.status === "drift" }).length
  readonly property int customCount: apps.filter(function(a) { return a.browser !== "" || a.profile !== "" }).length
  readonly property int bindingCount: apps.reduce(function(n, a) { return n + a.bindings.length }, 0)
  readonly property bool bindingsOff: !bindingsEnabled && apps.some(function(a) {
    return a.bindings.length > 0 && (a.browser !== "" || a.profile !== "")
  })
  readonly property var filteredApps: apps.filter(function(a) { return root.matches(a) })
  readonly property var legend: buildLegend(apps)

  readonly property color fg: root.bar ? root.bar.foreground : Commons.Color.foreground
  readonly property color muted: Qt.darker(fg, 1.4)
  readonly property color accent: Commons.Color.accent
  readonly property string fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
  readonly property real radius: Style.cornerRadius > 0 ? Style.space(8) : 0

  readonly property int browserWidth: Style.space(168)
  readonly property int profileWidth: Style.space(168)
  readonly property int iconSize: Style.space(30)

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  function tint(c, a) { return Qt.rgba(c.r, c.g, c.b, a) }

  // ---------------------------------------------------------------- palette

  FileView {
    id: themeColors
    path: Quickshell.env("HOME") + "/.local/state/omarchy/current/theme/colors.toml"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.loadPalette(text())
  }

  // Named colours first; themes without them still have color1..color6.
  function loadPalette(raw) {
    var found = {}
    var lines = String(raw || "").slice(0, 65536).split("\n")
    for (var i = 0; i < lines.length; i++) {
      var m = lines[i].match(/^\s*([A-Za-z0-9_]+)\s*=\s*["']?(#[0-9A-Fa-f]{6})\b/)
      if (m) found[m[1]] = m[2]
    }
    var order = [["blue", "color4"], ["magenta", "color5"], ["green", "color2"], ["orange", "color3"],
                 ["cyan", "color6"], ["yellow", "color11"], ["red", "color1"]]
    var out = []
    for (var j = 0; j < order.length; j++) {
      var v = found[order[j][0]] || found[order[j][1]]
      if (v && out.indexOf(v) < 0) out.push(v)
    }
    root.themePalette = out
  }

  // A profile keeps its colour: it's picked by the profile's place in its
  // browser's list, not by which apps happen to use it.
  function profileColor(browserId, dir) {
    if (!dir) return root.muted
    var pal = root.themePalette.length ? root.themePalette : [root.accent]
    var b = root.browserById(browserId || root.defaultBrowser)
    var idx = -1
    if (b) for (var i = 0; i < b.profiles.length; i++) if (b.profiles[i].dir === dir) idx = i
    if (idx < 0) {
      idx = 0
      for (var k = 0; k < dir.length; k++) idx = (idx * 31 + dir.charCodeAt(k)) % 997
    }
    // Another browser's profiles start further along the palette.
    var offset = 0
    for (var j = 0; j < root.browsers.length; j++) if (root.browsers[j].id === (browserId || root.defaultBrowser)) offset = j * 3
    return pal[(idx + offset) % pal.length]
  }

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
    var iconOk = function(v) { return /^[A-Za-z0-9][A-Za-z0-9._+-]{0,127}$/.test(v) || /^\/[^\x00-\x1f]{1,300}\.(png|svg)$/.test(v) }
    var keysOk = function(v) { return /^[A-Za-z0-9_]+( \+ [A-Za-z0-9_]+){0,5}$/.test(v) }

    var list = Array.isArray(data.apps) ? data.apps.slice(0, 200) : []
    var cleanApps = []
    for (var i = 0; i < list.length; i++) {
      var a = list[i] || {}
      var name = root.clip(a.name, 120)
      if (name === "") continue
      var browser = root.clip(a.browser, 80)
      var profile = root.clip(a.profile, 64)
      var icon = root.clip(a.icon, 300)
      var binds = Array.isArray(a.bindings) ? a.bindings.slice(0, 8) : []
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
        error: root.clip(a.error, 200),
        icon: iconOk(icon) ? icon : "",
        bindings: binds.filter(function(b) { return b && keysOk(String(b.keys)) })
                       .map(function(b) {
                         return { keys: String(b.keys), description: root.clip(b.description, 60), follows: b.follows === true }
                       })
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
    root.bindingsEnabled = data.bindingsEnabled === true
    root.browsers = cleanBrowsers
    // Rebuilding the rows destroys any open dropdown with them.
    root.openPopups = 0
    root.apps = cleanApps
    root.failed = false
    if (root.profileFilter !== "" && !root.legend.some(function(l) { return l.key === root.profileFilter }))
      root.profileFilter = ""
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

  // ---------------------------------------------------------------- search

  function profileKey(app) {
    return (app.browser || "") + "|" + (app.profile || "")
  }

  function buildLegend(list) {
    var groups = {}
    var order = []
    for (var i = 0; i < list.length; i++) {
      var a = list[i]
      var key = root.profileKey(a)
      if (!groups[key]) {
        var label = a.profile ? (a.profileName || a.profile) : strings.t("profile.none")
        if (a.browser) label = strings.t("legend.browser").arg(label).arg(a.browserName)
        groups[key] = { key: key, label: label, count: 0, browser: a.browser, profile: a.profile }
        order.push(key)
      }
      groups[key].count++
    }
    var out = order.map(function(k) { return groups[k] })
    out.sort(function(x, y) {
      if (!x.profile !== !y.profile) return x.profile ? -1 : 1
      return y.count - x.count || x.label.localeCompare(y.label)
    })
    return out
  }

  function matches(app) {
    if (root.profileFilter !== "" && root.profileKey(app) !== root.profileFilter) return false
    var q = root.query.trim().toLowerCase()
    if (q === "") return true
    var hay = [app.displayName, app.name, app.url, app.browserName, app.profileName, app.profile]
    for (var i = 0; i < app.bindings.length; i++)
      hay.push(app.bindings[i].description, root.keyLabel(app.bindings[i].keys))
    hay = hay.join("\n").toLowerCase()
    var words = q.split(/\s+/)
    for (var j = 0; j < words.length; j++)
      if (hay.indexOf(words[j]) < 0) return false
    return true
  }

  onQueryChanged: root.selected = 0
  onProfileFilterChanged: root.selected = 0
  onFilteredAppsChanged: if (root.selected >= filteredApps.length) root.selected = Math.max(0, filteredApps.length - 1)

  function moveSelection(step) {
    if (root.filteredApps.length === 0) return
    root.selected = (root.selected + step + root.filteredApps.length) % root.filteredApps.length
  }

  function clearSearch() {
    if (root.searchField) root.searchField.text = ""
    root.query = ""
    root.profileFilter = ""
  }

  function refocusSearch() {
    if (root.searchField && root.opened) root.searchField.forceActiveFocus()
  }

  // "SUPER + SHIFT + ALT + X" -> "Super+Shift+Alt+X"
  function keyLabel(keys) {
    var names = { SUPER: "Super", SHIFT: "Shift", CTRL: "Ctrl", CONTROL: "Ctrl", ALT: "Alt" }
    return String(keys).split(/\s*\+\s*/).map(function(k) { return names[k] || k }).join("+")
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
    if (!app || !app.desktopId) return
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

  onOpenedChanged: {
    if (opened) {
      themeColors.reload()
      refresh()
    } else {
      clearSearch()
    }
  }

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
    var parts = [
      strings.tn("status.apps", root.apps.length).arg(Commons.I18n.formatNumber(root.apps.length)),
      strings.tn("status.custom", root.customCount).arg(Commons.I18n.formatNumber(root.customCount))
    ]
    if (root.bindingCount > 0)
      parts.push(strings.tn("status.bindings", root.bindingCount).arg(Commons.I18n.formatNumber(root.bindingCount)))
    return parts.join("  ·  ")
  }

  // ---------------------------------------------------------------- panel

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(720))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: FocusScope {
      id: scope
      anchors.fill: parent
      implicitHeight: column.implicitHeight

      // Sees every key before the search line; whatever it leaves is typed.
      Item {
        id: keyCatcher
        Keys.onPressed: function(event) {
          if (root.openPopups > 0) return
          if (event.key === Qt.Key_Escape) {
            if (root.query !== "" || root.profileFilter !== "") root.clearSearch()
            else root.close()
            event.accepted = true
          } else if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
            root.switchPanel((event.modifiers & Qt.ShiftModifier) || event.key === Qt.Key_Backtab ? -1 : 1)
            event.accepted = true
          } else if (event.key === Qt.Key_Down) {
            root.moveSelection(1)
            event.accepted = true
          } else if (event.key === Qt.Key_Up) {
            root.moveSelection(-1)
            event.accepted = true
          } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            root.launch(root.filteredApps[root.selected])
            event.accepted = true
          }
        }
      }

      Column {
        id: column
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Style.space(12)

        // ---- Hero
        Item {
          width: parent.width
          implicitHeight: Math.max(heroTile.height, heroText.implicitHeight)

          Rectangle {
            id: heroTile
            width: Style.space(44)
            height: width
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            radius: root.radius > 0 ? Style.space(12) : 0
            readonly property color tone: root.driftCount > 0 ? Commons.Color.urgent : root.accent
            color: root.tint(tone, 0.16)
            border.width: 1
            border.color: root.tint(tone, 0.35)

            PlainText {
              anchors.centerIn: parent
              text: String.fromCodePoint(0xF0339)
              color: heroTile.tone
              font.pixelSize: Style.font.display
            }
          }

          Column {
            id: heroText
            anchors.left: heroTile.right
            anchors.leftMargin: Style.space(12)
            anchors.right: refreshButton.left
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)

            PlainText {
              width: parent.width
              text: strings.t("panel.title")
              font.pixelSize: Style.font.heading
              font.bold: true
              elide: Text.ElideRight
            }
            PlainText {
              width: parent.width
              text: root.busy ? strings.t("status.applying") : root.statusLine()
              color: root.driftCount > 0 ? Commons.Color.urgent : root.muted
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

        // ---- Search
        Rectangle {
          id: searchBox
          width: parent.width
          height: Style.space(36)
          radius: root.radius
          color: root.tint(root.fg, 0.05)
          border.width: 1
          border.color: filterInput.activeFocus ? root.tint(root.accent, 0.7) : root.tint(root.fg, 0.14)

          PlainText {
            id: searchGlyph
            anchors.left: parent.left
            anchors.leftMargin: Style.space(12)
            anchors.verticalCenter: parent.verticalCenter
            text: String.fromCodePoint(0xF0349) // nf-md-magnify
            color: filterInput.activeFocus ? root.accent : root.muted
            font.pixelSize: Style.font.title
          }

          FilterInput {
            id: filterInput
            anchors.left: searchGlyph.right
            anchors.leftMargin: Style.space(10)
            anchors.right: searchMeta.left
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            keyHandler: keyCatcher
            readOnly: root.openPopups > 0
            color: root.fg
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
            onTextChanged: root.query = text
            Component.onCompleted: root.searchField = filterInput
          }

          PlainText {
            anchors.fill: filterInput
            verticalAlignment: Text.AlignVCenter
            visible: filterInput.text === "" && !filterInput.preeditText
            text: strings.t("search.placeholder")
            color: root.muted
            elide: Text.ElideRight
          }

          Row {
            id: searchMeta
            anchors.right: parent.right
            anchors.rightMargin: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(8)

            PlainText {
              anchors.verticalCenter: parent.verticalCenter
              visible: root.query !== "" || root.profileFilter !== ""
              text: strings.t("search.count").arg(root.filteredApps.length).arg(root.apps.length)
              color: root.muted
              font.pixelSize: Style.font.caption
            }
            PlainText {
              anchors.verticalCenter: parent.verticalCenter
              visible: root.query !== "" || root.profileFilter !== ""
              text: String.fromCodePoint(0xF0156) // nf-md-close
              color: clearMouse.containsMouse ? root.accent : root.muted
              font.pixelSize: Style.font.body

              MouseArea {
                id: clearMouse
                anchors.fill: parent
                anchors.margins: -Style.space(4)
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: { root.clearSearch(); root.refocusSearch() }
              }
            }
            PlainText {
              anchors.verticalCenter: parent.verticalCenter
              visible: root.query === "" && root.profileFilter === ""
              text: strings.t("search.hint")
              color: root.tint(root.fg, 0.35)
              font.pixelSize: Style.font.caption
            }
          }

          MouseArea {
            anchors.fill: parent
            z: -1
            onClicked: root.refocusSearch()
          }
        }

        // ---- Profile legend: one coloured chip per profile in use; click to filter.
        Flow {
          width: parent.width
          spacing: Style.space(6)
          visible: root.legend.length > 1

          Repeater {
            model: root.legend
            Rectangle {
              id: legendChip
              required property var modelData
              readonly property bool on: root.profileFilter === modelData.key
              readonly property color tone: root.profileColor(modelData.browser, modelData.profile)
              height: legendRow.implicitHeight + Style.space(8)
              width: legendRow.implicitWidth + Style.space(18)
              radius: height / 2
              color: on ? root.tint(tone, 0.28) : legendMouse.containsMouse ? root.tint(tone, 0.16) : root.tint(tone, 0.08)
              border.width: 1
              border.color: root.tint(tone, on ? 0.9 : 0.35)

              Row {
                id: legendRow
                anchors.centerIn: parent
                spacing: Style.space(6)

                Rectangle {
                  anchors.verticalCenter: parent.verticalCenter
                  width: Style.space(8)
                  height: width
                  radius: width / 2
                  color: legendChip.tone
                }
                PlainText {
                  anchors.verticalCenter: parent.verticalCenter
                  text: legendChip.modelData.label
                  font.pixelSize: Style.font.bodySmall
                  font.bold: legendChip.on
                }
                PlainText {
                  anchors.verticalCenter: parent.verticalCenter
                  text: Commons.I18n.formatNumber(legendChip.modelData.count)
                  color: legendChip.tone
                  font.pixelSize: Style.font.bodySmall
                  font.bold: true
                }
              }

              MouseArea {
                id: legendMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                  root.profileFilter = legendChip.on ? "" : legendChip.modelData.key
                  root.refocusSearch()
                }
              }
            }
          }
        }

        // ---- Column headings
        Item {
          width: parent.width
          implicitHeight: headApp.implicitHeight
          visible: root.filteredApps.length > 0

          PanelSectionHeader {
            id: headApp
            x: Style.space(8)
            text: strings.t("column.app").toUpperCase()
            foreground: root.fg
            fontFamily: root.fontFamily
          }
          PanelSectionHeader {
            x: list.rowWidth - Style.space(4) - root.profileWidth - Style.space(8) - root.browserWidth
            text: strings.t("column.browserDefault").arg(root.defaultBrowserName || "Chromium").toUpperCase()
            foreground: root.fg
            fontFamily: root.fontFamily
          }
          PanelSectionHeader {
            x: list.rowWidth - Style.space(4) - root.profileWidth
            text: strings.t("column.profile").toUpperCase()
            foreground: root.fg
            fontFamily: root.fontFamily
          }
        }

        // ---- Apps
        ListView {
          id: list
          readonly property real rowWidth: width - (contentHeight > height ? Style.space(10) : 0)
          width: parent.width
          height: Math.min(contentHeight, Style.space(470))
          visible: root.filteredApps.length > 0
          model: root.filteredApps
          spacing: Style.space(4)
          clip: true
          cacheBuffer: 4000
          interactive: root.openPopups === 0
          boundsBehavior: Flickable.StopAtBounds
          currentIndex: root.selected
          highlightFollowsCurrentItem: false
          QQC.ScrollBar.vertical: QQC.ScrollBar { policy: QQC.ScrollBar.AsNeeded }
          onCurrentIndexChanged: if (currentIndex >= 0) positionViewAtIndex(currentIndex, ListView.Contain)

          delegate: AppRow {
            required property var modelData
            required property int index
            app: modelData
            current: index === root.selected && (root.query !== "" || root.profileFilter !== "" || root.selected > 0)
            width: list.rowWidth
          }
        }

        PlainText {
          visible: root.apps.length > 0 && root.filteredApps.length === 0
          width: parent.width
          topPadding: Style.space(8)
          bottomPadding: Style.space(8)
          horizontalAlignment: Text.AlignHCenter
          text: strings.t("search.none")
          color: root.muted
          wrapMode: Text.Wrap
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
            text: root.driftCount > 0 ? strings.t("footer.drift")
                : root.bindingsOff ? strings.t("footer.bindingsOff")
                : strings.t("footer.note")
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

  // One key binding as a small keycap chip: coloured by the app's profile when
  // the binding follows it, neutral when it opens Omarchy's default.
  component BindingChip: Rectangle {
    id: chip
    property var binding: ({})
    property string appName: ""
    property color tone: root.muted
    readonly property bool named: binding.description && binding.description !== appName

    height: chipRow.implicitHeight + Style.space(4)
    width: chipRow.implicitWidth + Style.space(12)
    radius: Style.cornerRadius > 0 ? Style.space(4) : 0
    color: root.tint(tone, 0.12)
    border.width: 1
    border.color: root.tint(tone, 0.45)

    Row {
      id: chipRow
      anchors.centerIn: parent
      spacing: Style.space(5)

      PlainText {
        anchors.verticalCenter: parent.verticalCenter
        text: String.fromCodePoint(0xF030C) // nf-md-keyboard
        color: chip.tone
        font.pixelSize: Style.font.caption
      }
      PlainText {
        anchors.verticalCenter: parent.verticalCenter
        text: root.keyLabel(chip.binding.keys)
        color: root.fg
        font.pixelSize: Style.font.caption
        font.bold: true
      }
      PlainText {
        anchors.verticalCenter: parent.verticalCenter
        visible: chip.named
        text: chip.binding.description || ""
        color: root.muted
        font.pixelSize: Style.font.caption
      }
    }
  }

  component AppRow: Rectangle {
    id: row
    property var app: ({})
    property bool current: false
    readonly property bool unsupported: app.status === "unsupported"
    readonly property bool custom: app.browser !== "" || app.profile !== ""
    readonly property color tone: app.status === "drift" ? Commons.Color.urgent : root.profileColor(app.browser, app.profile)
    readonly property string iconSource: !app.icon ? ""
        : app.icon.charAt(0) === "/" ? Util.fileUrl(app.icon) : Quickshell.iconPath(app.icon, true)

    implicitHeight: Math.max(rowText.implicitHeight, browserBox.implicitHeight, root.iconSize) + Style.space(12)
    radius: root.radius
    color: current ? root.tint(root.accent, 0.12)
         : rowHover.hovered ? root.tint(root.fg, 0.05)
         : "transparent"
    border.width: current || app.status === "drift" ? 1 : 0
    border.color: app.status === "drift" ? root.tint(Commons.Color.urgent, 0.5) : root.tint(root.accent, 0.45)

    HoverHandler { id: rowHover }

    // Profile stripe.
    Rectangle {
      id: stripe
      anchors.left: parent.left
      anchors.leftMargin: Style.space(3)
      anchors.verticalCenter: parent.verticalCenter
      width: Style.space(3)
      height: parent.height - Style.space(14)
      radius: width / 2
      color: row.tone
      opacity: row.custom || row.app.status === "drift" ? 1 : 0.25
    }

    // App icon, or its initial on a tinted tile when the theme has none.
    Item {
      id: iconBox
      anchors.left: stripe.right
      anchors.leftMargin: Style.space(9)
      anchors.verticalCenter: parent.verticalCenter
      width: root.iconSize
      height: root.iconSize

      Rectangle {
        anchors.fill: parent
        visible: appIcon.status !== Image.Ready
        radius: root.radius > 0 ? Style.space(7) : 0
        color: root.tint(row.tone, 0.18)
        border.width: 1
        border.color: root.tint(row.tone, 0.4)

        PlainText {
          anchors.centerIn: parent
          text: (row.app.displayName || "?").charAt(0).toUpperCase()
          color: row.tone
          font.pixelSize: Style.font.title
          font.bold: true
        }
      }

      Image {
        id: appIcon
        anchors.fill: parent
        source: row.iconSource
        sourceSize.width: root.iconSize * 2
        sourceSize.height: root.iconSize * 2
        fillMode: Image.PreserveAspectFit
        asynchronous: true
        smooth: true
        mipmap: true
      }
    }

    Column {
      id: rowText
      anchors.left: iconBox.right
      anchors.leftMargin: Style.space(10)
      anchors.right: browserBox.left
      anchors.rightMargin: Style.space(10)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(3)

      Item {
        width: parent.width
        implicitHeight: nameText.implicitHeight

        PlainText {
          id: nameText
          width: Math.min(implicitWidth, parent.width - openGlyph.width - Style.space(6))
          text: row.app.displayName
          color: launchMouse.containsMouse ? root.accent : root.fg
          font.bold: true
          font.underline: launchMouse.containsMouse
          elide: Text.ElideRight
        }
        PlainText {
          id: openGlyph
          anchors.left: nameText.right
          anchors.leftMargin: Style.space(6)
          anchors.verticalCenter: nameText.verticalCenter
          visible: launchMouse.containsMouse || row.current
          text: String.fromCodePoint(0xF03CC) // nf-md-open_in_new
          color: root.accent
          font.pixelSize: Style.font.caption
        }

        MouseArea {
          id: launchMouse
          anchors.fill: nameText
          enabled: row.app.desktopId !== ""
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: root.launch(row.app)
        }
      }

      PlainText {
        width: parent.width
        text: row.app.status === "drift" ? strings.t("row.drift")
            : row.unsupported ? strings.t("row.unsupported").arg(row.app.error)
            : row.app.kind === "handler" ? strings.t("row.handler").arg(row.app.url)
            : row.app.url.replace(/^https?:\/\//, "")
        color: row.app.status === "drift" || row.unsupported ? Commons.Color.urgent : root.muted
        font.pixelSize: Style.font.caption
        elide: Text.ElideMiddle
      }

      Flow {
        width: parent.width
        spacing: Style.space(4)
        visible: row.app.bindings && row.app.bindings.length > 0

        Repeater {
          model: row.app.bindings || []
          BindingChip {
            required property var modelData
            binding: modelData
            appName: row.app.displayName
            tone: modelData.follows ? row.tone : row.custom ? Commons.Color.urgent : root.muted
          }
        }
      }
    }

    Dropdown {
      id: browserBox
      anchors.right: profileBox.left
      anchors.rightMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      width: root.browserWidth
      showLabel: false
      enabled: !root.busy && !row.unsupported
      opacity: enabled ? 1 : 0.5
      fontFamily: root.fontFamily
      options: root.browserOptions()
      value: row.app.browser
      onPopupOpenChanged: {
        root.openPopups = Math.max(0, root.openPopups + (popupOpen ? 1 : -1))
        if (!popupOpen) root.refocusSearch()
      }
      onChanged: function(v) { root.setBrowser(row.app, v) }
    }

    Dropdown {
      id: profileBox
      anchors.right: parent.right
      anchors.rightMargin: Style.space(4)
      anchors.verticalCenter: parent.verticalCenter
      width: root.profileWidth
      showLabel: false
      enabled: !root.busy && !row.unsupported
      opacity: enabled ? 1 : 0.5
      fontFamily: root.fontFamily
      accent: row.app.profile ? row.tone : root.accent
      options: root.profileOptions(row.app.browser)
      value: row.app.profile
      onPopupOpenChanged: {
        root.openPopups = Math.max(0, root.openPopups + (popupOpen ? 1 : -1))
        if (!popupOpen) root.refocusSearch()
      }
      onChanged: function(v) { root.setProfile(row.app, v) }
    }
  }
}
