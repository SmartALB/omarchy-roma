import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// A Latin date line for the bar, and the menu that decides what it is made
// of. Button and panel live in one file because KeyboardPanel has to point
// its anchorItem at the button.
//
// The widget renders and schedules; everything it displays comes out of
// bin/clock-roman-kw. That script prints the whole line as `text` -- the
// Waybar custom-module shape it was written for, kept so the script stays
// usable outside this plugin -- and the same line again in labelled `parts`,
// which is what this widget reads. Leaving an element out is then a matter
// of not appending a piece, rather than parsing the sentence back apart.
Panel {
  id: root
  moduleName: "smartalb.roma"
  ipcTarget: "smartalb.roma"
  manageIpc: true

  // Second copy of what manifest.json says: QML cannot read the manifest,
  // because Omarchy's PluginRegistry is an instance rather than a singleton.
  readonly property string pluginVersion: "1.2.2"

  property var parts: ({})
  property string tooltip: ""
  property string scheduledMinute: ""

  readonly property bool vertical: bar ? bar.vertical : false
  readonly property string fontFam: bar ? bar.fontFamily : Style.font.family
  readonly property color fg: barForeground

  // ---- The elements, and the menu that switches them.
  //
  // One list, used three times: to declare the defaults, to build the menu,
  // and to assemble the line. An element added here needs no second edit
  // anywhere else in this file.
  readonly property var elements: [
    { key: "showWeekday", label: "Weekday",       example: "dies Iovis",      fallback: true  },
    { key: "showDate",    label: "Day and month", example: "III Septembri",   fallback: true  },
    { key: "showYear",    label: "Year",          example: "MMXXVI",          fallback: true  },
    { key: "showSeason",  label: "Season",        example: "autumno",         fallback: false },
    { key: "showTime",    label: "Time",          example: "XV·III",     fallback: true  },
    { key: "showDaypart", label: "Time of day",   example: "postmeridie",     fallback: false },
    { key: "showWeek",    label: "ISO week",      example: "hebdomada XXXVI", fallback: false }
  ]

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

  function fallbackFor(key) {
    for (var i = 0; i < elements.length; i++)
      if (elements[i].key === key) return elements[i].fallback === true
    return false
  }

  function enabled(key) {
    return flag(key, fallbackFor(key))
  }

  // Written to shell.json so the choice is the choice from then on, rather
  // than something that reverts on restart. Applied locally first, so the
  // menu row and the line both change on the click itself.
  function setElement(key, value) {
    var entry = {}
    for (var k in root.settings) entry[k] = root.settings[k]
    entry[key] = value === true
    root.settings = entry
    if (root.bar && root.bar.shell && typeof root.bar.shell.updateEntryInline === "function")
      root.bar.shell.updateEntryInline(root.moduleName, entry)
  }

  function toggleElement(key) {
    setElement(key, !enabled(key))
  }

  // Day and year form one segment when both are shown, and so do time and
  // the time of day -- "III Septembri MMXXVI", not "III Septembri - MMXXVI".
  // Segments are then joined by the separator, and an omitted piece never
  // leaves a dangling dash behind.
  readonly property string label: {
    if (!parts || parts.date === undefined) return ""

    function group(pieces) {
      return pieces.filter(function(p) { return p && p !== "" }).join(" ")
    }
    function pick(key, value) {
      return root.enabled(key) ? (value || "") : ""
    }

    var segments = [
      pick("showWeekday", parts.weekday),
      group([pick("showDate", parts.date), pick("showYear", parts.year)]),
      pick("showSeason", parts.season),
      group([pick("showTime", parts.time), pick("showDaypart", parts.daypart)]),
      pick("showWeek", parts.week)
    ]

    return segments.filter(function(s) { return s && s !== "" }).join(" — ")
  }

  // With every element off there is no line to show. The button still has to
  // exist -- it is the only way back to the menu -- so it falls back to the
  // plugin's initial and says so in its tooltip.
  readonly property bool empty: label === ""
  readonly property string buttonText: empty ? "R" : label

  // ---- Running the script.
  //
  // Qt.resolvedUrl returns a URL, and a URL percent-encodes -- an install
  // directory containing a space arrives as ".../my%20plugin/bin". Escaping
  // it later would make that value safe but still wrong, so it is decoded
  // here, once.
  readonly property string scriptPath:
    decodeURIComponent(Qt.resolvedUrl(".").toString().replace("file://", "")) + "bin/clock-roman-kw"

  // Absolute paths, so that a binary planted earlier in PATH cannot decide
  // what this widget executes, and the script path passed as an argv element
  // rather than through `bash -c` -- there is no shell to quote against, so
  // a directory with a space or a quote in it is a non-event. The timeout
  // bounds a script that hangs.
  //
  // The output bound is NOT applied here, and this comment used to claim it
  // was. It cannot be applied here: StdioCollector { waitForEnd: true }
  // buffers the producer to completion and only then hands over one string,
  // so a length check in onStreamFinished rejects a flood after having held
  // every byte of it for the whole runSeconds window -- which is the memory
  // the bound was supposed to prevent. bin/clock-roman-kw therefore caps its
  // own stdout with `head -c`, at the producer, where the bytes are never
  // passed on in the first place.
  //
  // maxOutBytes here is that same number, kept so this file states the
  // contract it relies on; test/run-tests.sh asserts the two stay equal. The
  // check below is a second belt over an already bounded stream. It is also
  // strictly weaker than the producer's: String.length counts UTF-16 code
  // units while `head -c` counts bytes, and the line carries multi-byte
  // characters (em dash, middle dot), so a stream the script truncated at
  // 8192 bytes always reads as fewer than 8192 here.
  readonly property int runSeconds: 10
  readonly property int maxOutBytes: 8192
  readonly property int boundaryDelayMs: 100

  function refresh() {
    if (!clockProc.running) clockProc.running = true
  }

  // The line changes once a minute, so the script still runs only once a
  // minute. SystemClock events may arrive up to 50 ms before the wall-clock
  // boundary, though. Running `date` immediately from that early event reads
  // the previous minute and leaves it painted for another full minute. Wait
  // 100 ms before starting the script so its wall-clock read is on the new
  // side of the boundary.
  //
  // Seconds precision is deliberate even though seconds are not displayed:
  // Quickshell's relative timer stops during suspend. On resume a minute-
  // precision clock can therefore take nearly a minute to fire, whereas this
  // clock notices the new minute within about a second. scheduledMinute keeps
  // the process itself at one invocation per displayed minute.
  Timer {
    id: minuteRefresh
    interval: root.boundaryDelayMs
    repeat: false
    onTriggered: root.refresh()
  }

  SystemClock {
    id: clock
    precision: SystemClock.Seconds
    onDateChanged: {
      var minute = Qt.formatDateTime(clock.date, "yyyyMMddHHmm")
      if (minute === root.scheduledMinute) return
      root.scheduledMinute = minute
      minuteRefresh.restart()
    }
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
        // Second belt only -- see maxOutBytes above for why the real bound
        // is in the script and why this comparison can never be the one that
        // fires first.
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
  visible: !vertical

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.buttonText
    tooltipText: root.empty
      ? "Roma - every element is switched off. Click to choose what to show."
      : root.tooltip
    hasVisualContent: root.buttonText !== ""
    horizontalMargin: 8.75
    verticalPadding: 8.75
    active: root.opened
    onPressed: function(b) { root.toggle() }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    contentWidth: panel.fittedContentWidth(Style.space(300))
    contentHeight: panel.fittedContentHeight(panelColumn.implicitHeight)

    Column {
      id: panelColumn
      width: parent.width
      spacing: Style.space(4)

      PanelSectionHeader {
        text: "Roma"
        foreground: root.fg
        fontFamily: root.fontFam
      }

      Repeater {
        model: root.elements

        Toggle {
          required property var modelData
          width: panelColumn.width
          label: modelData.label
          description: modelData.example
          foreground: root.fg
          accent: Commons.Color.accent
          fontFamily: root.fontFam
          checked: root.enabled(modelData.key)
          onClicked: root.toggleElement(modelData.key)
        }
      }
    }
  }
}
