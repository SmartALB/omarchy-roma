import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

// A Latin date line for the bar. The widget itself renders and schedules;
// everything it displays comes out of bin/clock-roman-kw, which is the
// same script this plugin was grown from and is kept unmodified.
//
// The script prints one JSON object -- {text, alt, tooltip} -- because that
// is the Waybar custom-module shape it was originally written for. Keeping
// that contract means the script stays useful outside this plugin.
BarWidget {
  id: root
  moduleName: "smartalb.roma"

  // Second copy of what manifest.json says: QML cannot read the manifest,
  // because Omarchy's PluginRegistry is an instance rather than a singleton.
  readonly property string pluginVersion: "1.1.1"

  property var parts: ({})
  property string tooltip: ""

  // Which elements the line is built from. Every one of them can be switched
  // off, because the full sentence is 82 characters and a bar that already
  // carries a tray has nowhere to put that -- the widget would render over
  // its neighbours rather than shrink. The defaults are the short form.
  readonly property bool showWeekday: flag("showWeekday", true)
  readonly property bool showDate:    flag("showDate", true)
  readonly property bool showYear:    flag("showYear", true)
  readonly property bool showSeason:  flag("showSeason", false)
  readonly property bool showTime:    flag("showTime", true)
  readonly property bool showDaypart: flag("showDaypart", false)
  readonly property bool showWeek:    flag("showWeek", false)

  // `omarchy bar set <id> <key> <value>` stores the value as a STRING unless
  // --json is passed, so shell.json can legitimately hold "false" as text.
  // Handing that to a bool property would read it by JS truthiness, and a
  // non-empty string is true -- switching an element off would switch it on.
  // Anything unrecognised falls back rather than guessing.
  function flag(key, fallback) {
    var value = setting(key, fallback)
    if (typeof value === "string") {
      var s = value.trim().toLowerCase()
      if (s === "true" || s === "1" || s === "yes" || s === "on") return true
      if (s === "false" || s === "0" || s === "no" || s === "off" || s === "") return false
      return fallback === true
    }
    return value === true
  }

  // Date and year are one segment when both are shown, and so are time and
  // the time of day -- "III Septembri MMXXVI", not "III Septembri — MMXXVI".
  // Segments are then joined by the separator, and an empty segment never
  // leaves a dangling dash behind.
  readonly property string label: {
    if (!parts || parts.date === undefined) return ""

    function group(pieces) {
      var kept = pieces.filter(function(p) { return p && p !== "" })
      return kept.join(" ")
    }

    var segments = [
      showWeekday ? parts.weekday : "",
      group([showDate ? parts.date : "", showYear ? parts.year : ""]),
      showSeason ? parts.season : "",
      group([showTime ? parts.time : "", showDaypart ? parts.daypart : ""]),
      showWeek ? parts.week : ""
    ]

    return segments.filter(function(s) { return s && s !== "" }).join(" — ")
  }

  // Qt.resolvedUrl returns a URL, and a URL percent-encodes -- an install
  // directory containing a space arrives as ".../my%20plugin/bin". Escaping
  // it later would make that value safe but still wrong, so it is decoded
  // here, once.
  readonly property string scriptPath:
    decodeURIComponent(Qt.resolvedUrl(".").toString().replace("file://", "")) + "bin/clock-roman-kw"

  // Absolute paths, so that a binary planted earlier in PATH cannot decide
  // what this widget executes, and the script path is passed as an argv
  // element rather than through `bash -c` -- there is no shell to quote
  // against, so a directory with a space or a quote in it is a non-event.
  // The timeout bounds a script that hangs; maxOutBytes bounds one that
  // floods, checked on this side because there is no pipeline to put a
  // `head` into.
  readonly property int runSeconds: 10
  readonly property int maxOutBytes: 8192

  function refresh() {
    if (clockProc.running) return
    clockProc.running = true
  }

  // The line changes once a minute, so it is rendered once a minute --
  // SystemClock fires on the minute boundary itself, which also means the
  // displayed minute turns over when it actually turns over.
  SystemClock {
    id: clock
    precision: SystemClock.Minutes
    onDateChanged: root.refresh()
  }

  Process {
    id: clockProc
    running: true
    command: [
      "/usr/bin/timeout", "-k", "2", String(root.runSeconds),
      "/usr/bin/bash", root.scriptPath
    ]

    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var raw = String(text || "").trim()
        if (raw === "" || raw.length > root.maxOutBytes) return
        try {
          var data = JSON.parse(raw)
          root.parts = data.parts || {}
          root.tooltip = String(data.tooltip || "")
        } catch (e) {
          // A malformed line is not worth blanking a working display over:
          // the previous minute's text stays until the next tick succeeds.
        }
      }
    }
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  // An 82-character Latin sentence has nowhere to go in a vertical bar, and
  // a stack of one glyph per line would not be the same widget. It stands
  // down rather than pretending.
  visible: label !== "" && !vertical

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.label
    tooltipText: root.tooltip
    hasVisualContent: root.label !== ""
    horizontalMargin: 8.75
    verticalPadding: 8.75
    pressable: false
  }
}
