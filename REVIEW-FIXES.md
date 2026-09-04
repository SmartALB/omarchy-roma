# Review fixes

Both findings against `7efde98b6094f692c21ca1b9f6594a6eb516bd24` were real and
are fixed. Neither was a false positive. This file records what changed, what
was measured, and the two places where I think the finding's *wording* is
narrower or wider than what the code actually does — with the measurement, not
an opinion.

**The short version for the reviewer:** the second finding was, if anything,
understated. The old check did not bound memory late — it did not bound memory
at any instant. It was a filter that ran after the bytes were already spent.
Measurement in [What the finding understates](#what-the-finding-understates).

Run `test/run-tests.sh` to reproduce every number below.

---

## Finding 1 — PATH-resolved executables

### What was wrong

`bin/clock-roman-kw` runs automatically once a minute, unattended, and every
external program it invoked was named bare. QML starting `/usr/bin/timeout`
and `/usr/bin/bash` absolutely bought nothing, because the script it started
then went looking through the inherited `PATH` for everything it actually did.

### Every name made absolute

Declared in one block at the top of `bin/clock-roman-kw`, and nowhere else in
the file, so the set is readable at a glance and a tool added later shows up as
a name that is not in the block:

| Name | Was | Now | Sites |
|---|---|---|---|
| interpreter | `#!/usr/bin/env bash` | `#!/usr/bin/bash` | 1 (shebang) |
| `date` | bare | `"$BIN_DATE"` = `/usr/bin/date` | 9 |
| `jq` | bare | `"$BIN_JQ"` = `/usr/bin/jq` | 1 |
| `head` | — | `"$BIN_HEAD"` = `/usr/bin/head` | 1 (new, from finding 2) |

Nine `date` sites, not eight: the reviewer's line list (28, 32–36, 54, 65, 91)
names eight lines, but line 32 onward is a run of five and line 91 is the
tooltip's `date +"%A …"`. Counting invocations rather than lines gives nine.

`printf` is a bash builtin and is not in the block; the test proves the point
behaviourally rather than trusting that judgement (see A4).

### What else in this repo resolves a name through the environment

Asked as a general question rather than fixing the two names the reviewer
listed, this turned up two more:

1. **The shebang.** `#!/usr/bin/env bash` resolves the *interpreter* through
   `PATH`. The widget never reaches it — it passes the script as an argument
   to `/usr/bin/bash` — but the README documents the script as usable from any
   Waybar-style bar, and that route executes it directly. Fixed, and A3 probes
   it by executing the file directly under a hostile `PATH`.
2. **`test/run-tests.sh` itself**, the file that did not exist yet when the
   question was asked. It is the file that decides whether everything else
   passes, so a `grep` or a `jq` taken from `PATH` there could report a green
   run that never happened. Its own binaries are therefore declared in the
   same one-block form (`BIN_BASH`, `BIN_CAT`, `BIN_CHMOD`, `BIN_CP`,
   `BIN_ENV`, `BIN_FALSE`, `BIN_GREP`, `BIN_HEAD`, `BIN_JQ`, `BIN_LS`,
   `BIN_MKDIR`, `BIN_MKTEMP`, `BIN_RM`, `BIN_SED`, `BIN_TIMEOUT`, `BIN_TR`,
   `BIN_WC`, `BIN_YES`), `dirname` was replaced by parameter expansion, and
   the suite passes with `PATH=/nonexistent`:

   ```
   $ env PATH=/nonexistent ./test/run-tests.sh   # exit 0
   ```

`BarWidget.qml` was already correct on this point and stays so; A9 pins it.

---

## Finding 2 — the bound was not applied at the source

### What was wrong

`BarWidget.qml:138` declared `maxOutBytes: 8192` and `:165` tested
`raw.length > root.maxOutBytes` inside `StdioCollector.onStreamFinished`.
`waitForEnd: true` means the collector buffers the producer to completion and
only then hands over a single string — so the check rejected a flood *after*
having held every byte of it for the whole ten-second window. The comment at
`:135` claimed it "bounds one that floods". It did not. That comment is the
reason this survived two reviews, and it is now the part of the fix I am least
willing to hand-wave: it has been rewritten to say where the bound is, why it
cannot be here, and that the surviving check is a second belt.

### Where the bound is now

At the producer, in `bin/clock-roman-kw`, as the last thing the script does:

```bash
readonly MAX_OUT_BYTES=8192
set +e
"$BIN_JQ" -cn … | "$BIN_HEAD" -c "$MAX_OUT_BYTES"
status=${PIPESTATUS[0]}
set -e
if (( status == 141 )); then
  printf '%s\n' "clock-roman-kw: output exceeded ${MAX_OUT_BYTES} bytes, truncated" >&2
  exit 0
fi
exit "$status"
```

`set +e` around the pipeline is not cosmetic: with `set -e` a non-zero pipeline
aborts the script before the next line can read `PIPESTATUS` at all.

The bound was **not** moved into QML as a `bash -c` pipeline. That would have
undone the other property the widget deliberately has — the script path passed
as an argv element, with no shell to quote against, so an install directory
containing a space or a quote is a non-event. The sibling project's `runner`
wraps arbitrary caller-supplied command lines and needs the wrapper; this
plugin runs exactly one script it owns, so the script bounds itself and QML
keeps its argv shape. That is the "may not need all of it" call.

### The measurements

| What | Value |
|---|---|
| Real output, today | **390 bytes** |
| Real output, longest form | **466 bytes** (`dies Mercurii`, `Augusto (Sextilis)`, `MMXXVIII`, `XXIII·XXXVIII`, `hebdomada XXXVIII`) |
| Ceiling | **8192 bytes** — ~17.6× the longest real answer |
| Bytes reaching the collector with the ceiling patched to 64 | **exactly 64** (A5) |
| Same, with `| head -c` removed | **386** (probe P5) |

The 466-byte figure was measured, not estimated: the script was copied with
`BIN_DATE` pointed at a stub reporting Wednesday 28 August 2028 23:38, ISO week
38, and its output counted.

### What the exit status does now

- **Normal run:** `0`.
- **Truncation:** `head` closes its read end after the Nth byte without
  draining the rest, so a producer still writing gets `SIGPIPE` and reports
  `141`. That is the ceiling doing its job on an oversized answer, not a
  failure — reporting it as one would give a spurious error to every caller
  that checks the exit status. It is written to stderr and the exit status is
  **`0`**. Measured in A6: exit 0, stdout exactly 64 bytes, stderr contains
  `truncated`.
- **A producer that really failed:** its own status, recovered with
  `${PIPESTATUS[0]}`. Measured in A7 with `BIN_JQ` pointed at `/usr/bin/false`:
  exit **1**. With the naive shape (`set -eu` without `pipefail`, `status=$?`)
  the same run reports exit **0** — probe P7. That is the defect the sibling
  project's comment warns about, reproduced here rather than taken on trust.

**Honest note on redundancy.** `set -euo pipefail` at the top of the script
already covers the `false | head` case on its own, so `${PIPESTATUS[0]}` is
belt-and-braces for it; probe P7 has to remove *both* to turn A7 red. I kept
`PIPESTATUS[0]` anyway because it names the producer specifically rather than
"the last thing in the pipeline that failed", and because it does not depend on
a flag set a hundred lines further up. The probe is documented as removing two
things, so nobody reads A7 as proving more than it does.

**Honest note on SIGPIPE.** The real script can never reach the 141 branch: its
~400 bytes fit the pipe buffer in a single write that completes before `head`
exits, so no `SIGPIPE` is delivered and the status is 0 whether or not the
branch exists. Measuring that branch therefore needs a producer larger than the
pipe buffer; A6 uses a stub that writes without end. Testing it against the real
output would have produced a green assertion that proved nothing.

---

## Tests

`test/run-tests.sh` — one file, no framework, no dependency the plugin does not
already have. Ten assertions, eleven probes, one pass/fail line. It never touches
the installed plugin, the running shell, or anything outside the repository and
`$TMPDIR`; every mutation is applied to a copy in `$TMPDIR`.

| # | Assertion | Probe that turns it red | Observed failure |
|---|---|---|---|
| A1 | script prints the JSON object the widget reads | *(baseline for the rest)* | — |
| A2 | a hostile `PATH` cannot change what the script runs | P1 bare `date`; P3 bare `head` | `PATH impostors were executed: date` / `head` |
| A3 | a hostile `PATH` cannot change the interpreter | P4 `#!/usr/bin/env bash` | `PATH impostors were executed: bash` |
| A4 | runs with `PATH` empty and environment cleared | P2 bare `jq` | `does not run with an empty PATH` |
| A5 | output is bounded by the producer | P5 remove `| head -c` | `expected exactly 64 bytes …, got 386` |
| A6 | truncation exits 0 and says so on stderr | P6 `exit "$status"` instead of `exit 0` | `truncation reported as failure: exit 141` |
| A7 | a failing producer still exits non-zero | P7 `set -eu` + `status=$?` | `a failing producer reported exit 0` |
| A8 | QML's declared bound equals the script's | P8 QML bound → 4096 | `script enforces 8192 bytes, QML declares 4096` |
| A9 | QML names its programs absolutely | P9 `"timeout"` in the Process command | `Process command contains unqualified program names: "timeout"` |
| A10 | QML reports the version the manifest declares, and no third copy exists | P10 QML version → 1.2.0; P11 README grows a version | `manifest says 1.2.1, BarWidget.qml reports 1.2.0` / `README declares a version too` |

A2/A3 are behavioural, not static: the script runs with a `PATH` containing
nothing but impostors for `date jq head env bash sh timeout cat sed tr awk
printf`, each of which touches a marker file and prints `THIS-IS-NOT-JSON`. The
assertion fails both on a marker appearing and on the output changing. A4 is the
stronger one and is there because the impostor set can only ever be a list
somebody wrote down: with `PATH` empty, *any* unqualified name simply fails to
resolve, whether or not anyone thought to impersonate it.

`mutate()` aborts the whole run if a probe's `sed` matches nothing. A probe that
silently changes no code would make its assertion "pass" for the wrong reason,
which is the exact failure mode this file exists to prevent.

Run output at the time of writing: `PASS  10 assertions, 11 probes`.

---

## Where I would push back, and where I would not

**Not disputed.** Both findings are correct as written and both were exploitable
in the ordinary sense: code running unattended every minute, with executable
selection delegated to an environment the widget does not control, and a
declared memory bound applied after the memory was already spent.

### What the finding understates

**One correction of degree, with the measurement.** The finding says the bound
"does not bound memory consumed during the ten-second execution window". True.
But the practical ceiling on that window was never `maxOutBytes` — it was
`timeout -k 2 10` plus whatever the producer could write in ten seconds, which
is unbounded. The old check bounded nothing at any point in time; it only
decided, afterwards, whether to parse. So the finding is if anything understated:
the number was not merely applied late, it was not a bound at all, it was a
filter.

**One thing worth recording for the next reviewer.** The surviving QML check
(`raw.length > root.maxOutBytes`) can now never fire, and not only because the
producer caps first: `String.length` counts UTF-16 code units while `head -c`
counts bytes, and the line carries multi-byte characters (em dash U+2014, middle
dot U+00B7). A stream the script truncated at exactly 8192 bytes always reads as
fewer than 8192 units on the QML side. It is kept as a declaration of the
contract and as a second belt, and both the comment and this file say so, so
nobody re-derives it as "the bound" a third time.

## The version pair, and why A10 exists

The release bump to `1.2.1` went out as `8720998` with only `manifest.json`
changed. `BarWidget.qml:25` carries the same number — QML cannot read the
manifest, because Omarchy's `PluginRegistry` is an instance rather than a
singleton — and it was missed, so the published tree said `1.2.1` in the
manifest and reported `1.2.0` from the widget, on a release whose entire
purpose was to not carry the number the marketplace had blocked.

The suite was green over that. That is the part worth recording, because A8
already binds exactly this shape — one value declared in two files because
neither can read the other — for the output bound. The pattern was present and
the version pair did not get it.

**A10** now binds `manifest.json`'s `.version` to `BarWidget.qml`'s
`pluginVersion`. It is not a synthetic assertion: run against the real
`8720998` tree it fails with

```
A10 RED against 8720998: manifest says 1.2.1, BarWidget.qml reports 1.2.0
```

**P10** probes it in the direction the drift actually goes — the manifest moves,
the QML lags.

**The README decision.** `README.md` declares no version; that is verified by
the assertion rather than assumed. The rule chosen is that A10 binds values the
software *reports about itself* — the manifest the marketplace reads and the
property the widget exposes — and leaves prose out: documentation that mentions
a release in a sentence is a different question, answered by reading it, not by
string equality. But "the README has no version" is a fact that can quietly stop
being true, and a third copy nobody thought about is exactly how the second copy
drifted. So A10's second clause fails if a semver-shaped token appears in
`README.md` at all, with a message telling the reader to add it to the binding
or drop it. **P11** probes that clause on its own, because half an assertion
nobody has seen fail is still not evidence.

`BarWidget.qml` is corrected to `1.2.1` in this commit, together with the
assertion, so the fix and the thing that binds it land as one change.
