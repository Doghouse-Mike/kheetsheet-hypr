import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import QtQuick
import qs.Commons as Commons
import "i18n.js" as I18n

// Overlay plugin: shows the currently focused app's real keyboard shortcuts,
// pulled live from com.kheetsheet.HyprDaemon (this project's own AT-SPI-reading
// D-Bus service, ported from https://github.com/Doghouse-Mike/kheetsheet).
// Talks to the daemon through session.py rather than a direct D-Bus binding:
// Quickshell has no generic D-Bus client QML type (checked - only
// Quickshell.DBusMenu exists, which is special-purpose). One session.py runs
// per open and holds one D-Bus connection, because the daemon only accepts an
// action from the connection that fetched the shortcuts.
Item {
  id: root

  property var shell: null
  property var manifest: null
  property bool opened: false

  property string appName: ""
  property var items: []
  property var groupedItems: []
  property string loadError: ""
  property bool loading: false
  property int selectedIndex: -1
  property string filterText: ""
  // Set once a native-overlay attempt has been made for the current
  // open() session, successful or not, so the offer isn't repeated after
  // a failure within the same sitting.
  property bool nativeAttempted: false
  // The running session.py for the current open(), or null.
  property var session: null
  // True when the current item list came from the terminal builtin-keymap
  // fallback (see terminal_shortcuts.py), not the app's own real
  // accessibility data - surfaced so the header can say so honestly, same
  // principle as the native-overlay path.
  property bool builtinSource: false

  // Bounds on what's accepted from the daemon before it's parsed/rendered -
  // the daemon already bounds what it sends, but the QML side doesn't trust
  // that alone (defense in depth against a stale/incompatible daemon build).
  readonly property int maxResponseChars: 2000000
  readonly property int maxItems: 2000
  readonly property int maxStringLen: 200

  property color background: Commons.Color.menu.background
  property color foreground: Commons.Color.menu.text
  property color borderColor: Commons.Color.menu.border
  property color scrim: Commons.Color.menu.scrim
  property color selectedBackground: Commons.Color.menu.selectedBackground
  property color selectedText: Commons.Color.menu.selectedText
  property string fontFamily: Commons.Style.font.menuFamily

  readonly property var filtered: {
    var q = root.filterText.toLowerCase()
    if (!q) return root.items
    return root.items.filter(function (it) {
      return it.label.toLowerCase().indexOf(q) !== -1
        || it.group.toLowerCase().indexOf(q) !== -1
    })
  }

  function rebuildModel() {
    listModel.clear()
    var list = root.filtered
    for (var i = 0; i < list.length; i++) {
      listModel.append({
        groupName: list[i].group,
        label: list[i].label,
        key: list[i].key,
        itemIndex: root.items.indexOf(list[i])
      })
    }
    root.selectedIndex = listModel.count > 0 ? 0 : -1
  }

  function setFilter(text) {
    root.filterText = text
    rebuildModel()
  }

  // Validates/clamps whatever the daemon sent before it ever reaches the
  // model: caps item count and truncates each field's length, and coerces
  // non-string fields to strings rather than trusting the shape.
  function clampItems(rawItems) {
    if (!Array.isArray(rawItems)) return []
    var out = []
    var n = Math.min(rawItems.length, root.maxItems)
    for (var i = 0; i < n; i++) {
      var it = rawItems[i] || {}
      out.push({
        group: String(it.group || "").slice(0, root.maxStringLen),
        label: String(it.label || "").slice(0, root.maxStringLen),
        key: String(it.key || "").slice(0, root.maxStringLen)
      })
    }
    return out
  }

  // Maps one of the daemon's stable error_code values (see __main__.py) to
  // localized display text. `raw` is the daemon's own English `error`
  // string, used only as a last-resort fallback for a code this build
  // doesn't recognize yet (e.g. talking to a newer/older daemon) - never
  // shown as-is when a real code is present, so this is where all
  // user-facing error strings actually live, not on the daemon.
  function resolveDaemonError(code, app, raw) {
    switch (code) {
      case "no_active_window": return I18n.tr("no_active_window")
      case "ydotool_missing": return I18n.tr("ydotool_missing")
      case "refocus_failed": return I18n.tr("refocus_failed")
      case "no_native_overlay": return I18n.tr("no_native_overlay", { app: app })
      case "parse_error": return I18n.tr("parse_error")
      case "daemon_unreachable": return I18n.tr("daemon_unreachable")
      case "invalid_session": return I18n.tr("invalid_session")
      case "send_failed": return I18n.tr("send_failed")
      default: return raw || I18n.tr("daemon_unreachable")
    }
  }

  function fail(message) {
    root.loadError = message
    root.appName = ""
    root.items = []
    root.builtinSource = false
    rebuildModel()
  }

  function handleShortcuts(line) {
    root.loading = false
    fetchTimeout.stop()
    try {
      if (line.length > root.maxResponseChars)
        throw new Error("response too large")
      var payload = JSON.parse(line)
      root.appName = typeof payload.app === "string" ? payload.app : ""
      root.items = clampItems(payload.items)
      root.builtinSource = payload.source === "builtin"
      root.loadError = root.appName === "" ? I18n.tr("no_active_window") : ""
      rebuildModel()
    } catch (e) {
      endSession()
      fail(I18n.tr("parse_error"))
    }
  }

  // One session.py process. The first line it prints is the shortcut list, the
  // second is the result of the one action it was sent. A session that has been
  // replaced by a newer open() may still finish its action, but no longer
  // touches the panel.
  Component {
    id: sessionComponent

    Process {
      id: proc
      property bool fetched: false
      property bool finished: false
      // "" until an action is sent, then "invoke" or "native".
      property string action: ""

      command: ["/usr/bin/python3", "-I",
                decodeURIComponent(Qt.resolvedUrl("session.py").toString().replace(/^file:\/\//, ""))]
      stdinEnabled: true
      stdout: SplitParser {
        onRead: function (line) {
          if (proc.finished) return
          if (!proc.fetched) {
            proc.fetched = true
            if (root.session === proc) root.handleShortcuts(line)
          } else if (proc.action === "native") {
            proc.finished = true
            if (root.session === proc) root.handleNativeResult(line)
          } else if (proc.action === "invoke") {
            proc.finished = true
            if (line !== '{"ok": true}')
              console.warn("kheetsheet: the shortcut was not run")
          }
        }
      }
      onExited: function (exitCode) {
        if (root.session === proc) {
          root.session = null
          if (!proc.fetched) {
            root.loading = false
            fetchTimeout.stop()
            root.fail(I18n.tr("daemon_unreachable"))
          } else if (proc.action === "native" && !proc.finished) {
            root.handleNativeResult("")
          }
        }
        if (proc.action === "invoke" && !proc.finished)
          console.warn("kheetsheet: the shortcut was not run, exit code", exitCode)
        proc.destroy()
      }
    }
  }

  // Ends the current session, unless it's still carrying out an action: that
  // one is left to finish, and exits by itself (session.py has timeouts).
  function endSession() {
    var proc = root.session
    if (!proc || proc.action !== "") return
    root.session = null
    proc.running = false
  }

  function sendAction(action, line) {
    var proc = root.session
    if (!proc || !proc.fetched || proc.action !== "") return false
    proc.action = action
    proc.write(line + "\n")
    return true
  }

  // Kills a hung session rather than letting it (and the panel's "loading"
  // state) sit forever if the daemon is wedged or unreachable in a way that
  // doesn't fail fast.
  Timer {
    id: fetchTimeout
    interval: 3000
    onTriggered: {
      if (!root.loading) return
      root.loading = false
      endSession()
      fail(I18n.tr("daemon_unreachable"))
    }
  }

  function activate(itemIndex) {
    if (itemIndex < 0 || itemIndex >= root.items.length) return
    sendAction("invoke", "invoke " + itemIndex)
    root.dismiss()
  }

  function activateSelected() {
    if (root.selectedIndex < 0 || root.selectedIndex >= listModel.count) return
    root.activate(listModel.get(root.selectedIndex).itemIndex)
  }

  // Opt-in only, explicit and user-triggered - see HANDOVER.md for the full
  // reasoning. This is the one path in the whole plugin that results in a
  // real synthetic key event being sent to whatever app was focused, via
  // the daemon's TryNativeOverlay. Closing this panel first (opened=false)
  // is required, not cosmetic: WlrKeyboardFocus.Exclusive means this panel
  // holds real Wayland keyboard focus while shown, and the target app must
  // hold it instead for the daemon's synthetic keypress to actually reach
  // it rather than being swallowed here.
  //
  // Deliberately does not scrape or re-render whatever the app then shows -
  // it just triggers the app's own native shortcuts overlay and leaves it
  // on screen, unthemed, for the user to close themselves. Kheetsheet only
  // reopens itself here if the attempt failed outright, to report why.
  function handleNativeResult(line) {
    root.loading = false
    nativeTimeout.stop()
    var ok = false
    var shown = true
    var errorCode = "daemon_unreachable"
    var errorApp = ""
    var errorRaw = ""
    if (line) {
      try {
        if (line.length > root.maxResponseChars)
          throw new Error("response too large")
        var payload = JSON.parse(line)
        ok = payload.ok === true
        shown = payload.shown !== false
        errorCode = typeof payload.error_code === "string" ? payload.error_code : ""
        errorApp = typeof payload.app === "string" ? payload.app : ""
        errorRaw = typeof payload.error === "string" ? payload.error : ""
      } catch (e) {
        errorCode = "parse_error"
      }
    }
    if (!ok) {
      root.opened = true
      root.loadError = resolveDaemonError(errorCode, errorApp, errorRaw)
      rebuildModel()
      Qt.callLater(function () { keyCatcher.forceActiveFocus() })
    } else if (!shown) {
      // The send succeeded but no new window showed up - most likely
      // this app has no shortcuts overlay of its own. Reopen and say so
      // plainly instead of just leaving the user looking at their desktop.
      root.opened = true
      root.loadError = I18n.tr("no_shortcuts_to_display", {
        reason: resolveDaemonError(errorCode, errorApp, errorRaw)
      })
      rebuildModel()
      Qt.callLater(function () { keyCatcher.forceActiveFocus() })
    }
  }

  // Kills a hung native-overlay attempt (daemon wedged mid focus-cycle, or
  // session.py itself stuck) instead of leaving the panel hidden indefinitely
  // with no way back in.
  Timer {
    id: nativeTimeout
    interval: 6000
    onTriggered: {
      var proc = root.session
      if (!proc || proc.action !== "native") return
      root.session = null
      proc.running = false
      handleNativeResult("")
    }
  }

  function tryNativeOverlay() {
    if (root.nativeAttempted) return
    if (!sendAction("native", "native")) return
    root.nativeAttempted = true
    root.loading = true
    root.loadError = ""
    // Release exclusive keyboard focus (hides this panel) so the target
    // app can actually receive the synthetic keypress the daemon is about
    // to send it. Only reopened by handleNativeResult() on failure.
    root.opened = false
    nativeTimeout.restart()
  }

  function open(payloadJson) {
    root.opened = true
    root.filterText = ""
    root.appName = ""
    root.items = []
    root.loadError = ""
    root.loading = true
    root.nativeAttempted = false
    root.builtinSource = false
    listModel.clear()
    root.selectedIndex = -1
    endSession()
    nativeTimeout.stop()
    root.session = sessionComponent.createObject(root, { running: true })
    fetchTimeout.restart()
    Qt.callLater(function () { keyCatcher.forceActiveFocus() })
  }

  function close() {
    endSession()
    root.opened = false
  }

  function dismiss() {
    endSession()
    root.opened = false
    if (root.shell && typeof root.shell.hide === "function")
      root.shell.hide((root.manifest && root.manifest.id) || "doghouse-mike.kheetsheet-hypr")
  }

  function toggle() {
    if (root.opened) root.dismiss()
    else root.open("{}")
  }

  ListModel { id: listModel }

  PanelWindow {
    id: panel
    visible: root.opened
    anchors { top: true; bottom: true; left: true; right: true }
    color: "transparent"
    WlrLayershell.namespace: "kheetsheet"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
    exclusionMode: ExclusionMode.Ignore

    Rectangle {
      anchors.fill: parent
      color: root.scrim
    }

    MouseArea {
      anchors.fill: parent
      onClicked: root.dismiss()
    }

    Rectangle {
      id: card
      width: Math.min(Commons.Style.space(520), panel.width - Commons.Style.gapsOut * 2)
      height: Math.min(Commons.Style.space(600), panel.height - Commons.Style.gapsOut * 2)
      anchors.centerIn: parent
      radius: Commons.Style.cornerRadius
      color: root.background
      border.color: root.borderColor
      border.width: 1

      MouseArea { anchors.fill: parent; onClicked: {} }

      Column {
        anchors.fill: parent
        anchors.margins: Commons.Style.spacing.panelPadding
        spacing: Commons.Style.space(8)

        Text {
          width: parent.width
          elide: Text.ElideRight
          textFormat: Text.PlainText
          text: (root.appName ? root.appName : (root.filterText.length ? root.filterText : "kheetsheet"))
            + (root.builtinSource ? I18n.tr("builtin_keymap_suffix") : "")
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Commons.Style.font.title
        }

        Text {
          width: parent.width
          visible: root.filterText.length > 0
          textFormat: Text.PlainText
          text: root.filterText
          color: root.foreground
          opacity: 0.6
          font.family: root.fontFamily
        }

        Rectangle {
          width: parent.width
          height: 1
          color: root.borderColor
          opacity: 0.5
        }

        Text {
          visible: root.loading
          width: parent.width
          textFormat: Text.PlainText
          text: I18n.tr("reading_shortcuts")
          color: root.foreground
          opacity: 0.6
          font.family: root.fontFamily
        }

        Column {
          visible: !root.loading && root.items.length === 0
          width: parent.width
          spacing: Commons.Style.space(8)

          Text {
            width: parent.width
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            text: root.loadError.length > 0
              ? root.loadError
              : I18n.tr("no_shortcuts_found", { app: root.appName })
            color: root.foreground
            opacity: 0.6
            font.family: root.fontFamily
          }

          // Opt-in only: never triggered automatically. Hides this panel and
          // sends a real synthetic keypress to the app that was focused
          // before this overlay opened, to try its own native shortcuts
          // dialog (GTK4/libadwaita apps commonly have one on
          // Ctrl+Shift+/). That dialog is left on screen as-is, unthemed -
          // this project doesn't read or re-render it. See HANDOVER.md.
          Text {
            visible: !root.nativeAttempted
            width: parent.width
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            text: I18n.tr("try_native_overlay", { app: root.appName || I18n.tr("this_app") })
            color: root.foreground
            opacity: nativeHint.containsMouse ? 1.0 : 0.75
            font.family: root.fontFamily
            font.underline: true

            MouseArea {
              id: nativeHint
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: root.tryNativeOverlay()
            }
          }
        }

        ListView {
          id: list
          visible: !root.loading && root.items.length > 0
          width: parent.width
          height: parent.height - Commons.Style.space(90)
          clip: true
          model: listModel
          currentIndex: root.selectedIndex

          section.property: "groupName"
          section.criteria: ViewSection.FullString
          section.delegate: Rectangle {
            width: list.width
            height: Commons.Style.space(24)
            color: "transparent"
            Text {
              anchors.left: parent.left
              anchors.leftMargin: Commons.Style.space(4)
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: section
              color: root.foreground
              opacity: 0.55
              font.family: root.fontFamily
              font.bold: true
            }
          }

          delegate: Rectangle {
            required property int index
            required property string label
            required property string key
            required property int itemIndex
            width: ListView.view.width
            height: Commons.Style.space(26)
            color: index === root.selectedIndex ? root.selectedBackground : "transparent"

            Text {
              anchors.left: parent.left
              anchors.leftMargin: Commons.Style.space(10)
              anchors.right: shortcutText.left
              anchors.rightMargin: Commons.Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              elide: Text.ElideRight
              textFormat: Text.PlainText
              text: label
              color: index === root.selectedIndex ? root.selectedText : root.foreground
              font.family: root.fontFamily
            }

            Text {
              id: shortcutText
              anchors.right: parent.right
              anchors.rightMargin: Commons.Style.space(10)
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: key
              color: index === root.selectedIndex ? root.selectedText : root.foreground
              opacity: 0.6
              font.family: root.fontFamily
            }

            MouseArea {
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onContainsMouseChanged: if (containsMouse) root.selectedIndex = index
              onClicked: root.activate(itemIndex)
            }
          }
        }
      }

      Item {
        id: keyCatcher
        anchors.fill: parent
        focus: true

        Keys.priority: Keys.BeforeItem
        Keys.onPressed: function (event) {
          if (event.key === Qt.Key_Escape) {
            if (root.filterText) root.setFilter("")
            else root.dismiss()
            event.accepted = true
          } else if (event.key === Qt.Key_Down) {
            if (root.selectedIndex < listModel.count - 1) root.selectedIndex++
            event.accepted = true
          } else if (event.key === Qt.Key_Up) {
            if (root.selectedIndex > 0) root.selectedIndex--
            event.accepted = true
          } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            if (root.items.length === 0 && !root.nativeAttempted && !root.loading)
              root.tryNativeOverlay()
            else
              root.activateSelected()
            event.accepted = true
          } else if (event.key === Qt.Key_Backspace) {
            root.setFilter(root.filterText.slice(0, -1))
            event.accepted = true
          } else if (event.text && event.text.length === 1
                     && event.text.charCodeAt(0) >= 32
                     && event.text.charCodeAt(0) !== 127) {
            root.setFilter(root.filterText + event.text)
            event.accepted = true
          }
        }
      }
    }
  }
}
