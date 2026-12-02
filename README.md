# Roma

A Latin date line for the Omarchy bar. Permanently visible, in Roman
numerals. Out of the box:

```
dies Iovis — III Septembri MMXXVI — XV·III
```

and with every element switched on:

```
dies Iovis — III Septembri MMXXVI — autumno — XV·III postmeridie — hebdomada XXXVI
```

Weekday, day, month, year, season, time, time of day and ISO week — each of
them optional, all of them in Latin. Clicking the line opens a menu that
switches the elements on and off. It is a decoration that happens to tell
the time.

## Screenshot

![The line in a real bar, enlarged below it, and the element menu beside it](preview.png)

The line as it sits in a real bar, the same line enlarged, and the menu a
click on it opens. The Roman workspace numerals at the left of the strip
are **not** part of this plugin — they come from a separate local module
and appear only because that is the bar the screenshot was taken from.
Installing Roma gives you the line and its menu, nothing else.

## Configuration

**Click the line.** A menu opens with one switch per element; flip them and
the line changes under it immediately. The choice is written to
`shell.json`, so it survives a restart.

The elements and their defaults:

| Setting | Shows | Default |
|---|---|---|
| Weekday | `dies Iovis` | on |
| Day and month | `III Septembri` | on |
| Year | `MMXXVI` | on |
| Season | `autumno` | **off** |
| Time | `XV·III` | on |
| Time of day | `postmeridie` | **off** |
| ISO week | `hebdomada XXXVI` | **off** |

Day and year form one segment when both are on, and so do time and time of
day: `III Septembri MMXXVI`, not `III Septembri — MMXXVI`. Switching an
element off never leaves a dangling separator behind. Switch every one of
them off and the button falls back to a bare `R` — there has to be
something left to click on to get the menu back.

The same switches from the command line, for a scripted setup:

```bash
omarchy bar set smartalb.roma showWeek true --json
omarchy bar set smartalb.roma showSeason false --json
```

**Pass `--json` there.** Without it the value is stored as the string
`"true"` or `"false"` rather than a boolean. Roma reads both forms
correctly, but the JSON form is what the setting is meant to be, and other
tools reading `shell.json` will expect it.

### Why three of them start off

With everything on, the line is 82 characters — roughly a third of a
1920 px bar, and more than a 2256 px laptop bar has left once a tray is in
it, where it will render over its neighbours rather than shrink. The
default is therefore the short form at 42 characters, which fits alongside
other widgets. Turn the rest on if your bar has the room; that is what they
are there for.

In a **vertical** bar the widget hides itself: a Latin sentence cannot be
stacked one glyph per line and still be this widget.

## Install

```
omarchy plugin add https://github.com/SmartALB/omarchy-roma.git --enable
```

The directory is named after the plugin id from the manifest, not after the
repository: it lands in `~/.config/omarchy/plugins/smartalb.roma/`.

Leaving off `--enable` installs the plugin disabled, so the code can be read
first. Enable it afterwards with:

```
omarchy plugin enable smartalb.roma
```

Either way, restart the shell once so the QML is picked up:

```
omarchy-restart-shell
```

## Removal

```
omarchy plugin remove smartalb.roma
```

That takes the plugin directory and its entry in `shell.json`. The plugin
keeps no state anywhere else — nothing survives a removal, because there is
nothing to survive.

## What it does, precisely

The widget renders and schedules. Everything it displays is produced by
`bin/clock-roman-kw`, a Bash script that prints a single JSON object:

```json
{
  "text": "...", "alt": "...", "tooltip": "...",
  "parts": { "weekday": "...", "date": "...", "year": "...", "season": "...",
             "time": "...", "daypart": "...", "week": "..." }
}
```

`text` is the whole line, in the Waybar custom-module shape, kept
deliberately: the script stays usable outside this plugin, from any bar
that can run a command. `parts` is what the widget actually reads — the
same line in labelled pieces, so switching an element off is a matter of
leaving a piece out rather than parsing the sentence back apart.

- **Numerals** are classical subtractive form (`IV`, not `IIII`). Zero
  prints as `N` for *nulla*, since Roman numerals have no zero.
- **Months** carry their Latin ablative name, and July and August also name
  what they were before Caesar and Augustus: `Iulio (Quintilis)`,
  `Augusto (Sextilis)`.
- **Time of day** is a Latin term rather than AM/PM — `mane`,
  `antemeridie`, `meridie`, `postmeridie`, `vespera`, `nocte`.
- **Season** is ablative: `hieme`, `vere`, `aestate`, `autumno`.
- **`hebdomada`** is the ISO week number, which is a modern quantity in
  Roman dress and makes no claim otherwise.
- **The tooltip** is the same moment in plain local notation, for when you
  actually need to read the date.

### What it is not

The date is the modern one, written in Roman numerals. It is *not* the
Roman calendar: there is no counting backwards from Kalendae, Nonae and
Idus, no *ab urbe condita* year, and the hours are fixed modern hours
rather than the twelve variable *horae temporales* between sunrise and
sunset. If you came here expecting a reconstruction, this is not one.

## How it runs

The line changes once a minute and is therefore produced once a minute. The
scheduler watches a seconds-precision `SystemClock`, but starts the script only
when its minute changes. Seconds precision lets it recover within about a
second after suspend instead of waiting for the remainder of a frozen minute
timer.

Quickshell clock events may arrive up to 50 ms before the real wall-clock
boundary. Because the script reads the wall clock independently with `date`,
starting it from that early event can capture the previous minute and leave it
visible for another full minute. Roma waits 100 ms after the event before
running the script, putting that read safely on the new side of the boundary.

The script is invoked as `timeout -k 2 10 /usr/bin/bash <path>`: absolute
paths, so nothing planted earlier in `PATH` decides what runs, and the
script path passed as an argv element rather than through `bash -c`, so
there is no shell to quote against. A malformed or empty result leaves the
previous minute's text in place rather than blanking a working display.

`bin/clock-roman-kw` follows the same rule one level down. It runs
automatically once a minute, so every program it invokes is named by its
absolute path, and all three are declared in one block at the top of the
file — `/usr/bin/date`, `/usr/bin/jq`, `/usr/bin/head` — with the shebang
`#!/usr/bin/bash` rather than `#!/usr/bin/env bash`, which would resolve the
interpreter itself through `PATH`. The script runs correctly with `PATH`
unset entirely, and the tests below prove it by running it that way.

**The output bound is applied by the producer**, in the script:
`jq … | head -c 8192`. It cannot be applied on the reading side, because the
widget collects stdout with `StdioCollector { waitForEnd: true }`, which
buffers the whole stream before handing over a single string — a length
check there rejects a flood only after having held every byte of it.
`BarWidget.qml` declares the same number as a second belt, and the tests
assert that the two stay equal. The real object is 390 bytes, 466 in its
longest form, so 8192 is a ceiling that normal operation never approaches.

Because `head` closes the pipe after its 8192nd byte, an oversized producer
would be killed by `SIGPIPE` and report 141. That is a truncation, not a
failure: the script reports it on stderr and exits `0`. Any other non-zero
status is the producer's own, recovered with `${PIPESTATUS[0]}` — a bare
`jq … | head -c N` would report `head`'s status and throw the script's away.

Requires `bash`, `jq`, GNU `date` and `head`, all in `/usr/bin`.

## Tests

```bash
test/run-tests.sh
```

One script, no framework, no dependencies beyond the ones the plugin already
requires. It runs the real `bin/clock-roman-kw` under a `PATH` containing
nothing but hostile impostors, and again with `PATH` empty; it measures the
bytes and the exit status the real pipeline produces; and it compares the
bound `BarWidget.qml` declares with the one the script enforces.

Every assertion is followed by a **probe**: a one-line mutation of a copy of
the file that must turn that assertion red — a bare `date`, an
`#!/usr/bin/env bash` shebang, a missing `| head -c`, a naive `$?` after the
pipe. An assertion nobody has seen fail is not evidence, so the run fails
both when an assertion fails and when a probe fails to kill one.

## Support & Zaps

If you find this project useful, sats and Nostr zaps are always appreciated:

- **Lightning / BIP-353:** `₿kiwiappeal50@phoenixwallet.me`
- **Nostr:** [`npub1lg7fsn24xm47yx7yr7xl2wgwjw2wcn06daxtverq068dtgwkd98sf6ge63`](https://njump.me/npub1lg7fsn24xm47yx7yr7xl2wgwjw2wcn06daxtverq068dtgwkd98sf6ge63)

## License

MIT. See [LICENSE](LICENSE).
