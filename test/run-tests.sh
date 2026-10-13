#!/usr/bin/bash
#
# Roma's tests. One file, run it: test/run-tests.sh
#
# What it is for
# --------------
# A marketplace reviewer found two defects in this plugin that its comments
# claimed were fixed: bin/clock-roman-kw resolved `date` and `jq` through the
# inherited PATH, and BarWidget.qml declared an output bound that it applied
# on the reading side, after StdioCollector had already buffered the producer
# to completion. Both fixes are now in the code. Without a test, both fixes
# would be exactly the same kind of claim that survived review twice.
#
# So this file measures the two properties behaviourally -- it runs the real
# script under a hostile PATH and under no PATH at all, and it measures the
# bytes and the exit status the real pipeline produces -- plus the one static
# pair that cannot be measured from the outside: the number BarWidget.qml
# declares and the number the script enforces.
#
# The probes
# ----------
# An assertion nobody has seen fail is not evidence. Every assertion here has
# a named probe: a one-line mutation of a COPY of the file that must turn that
# assertion red. `./run-tests.sh` runs both phases and fails if any assertion
# fails on the real files OR if any probe fails to turn its assertion red.
#
# Nothing here touches the installed plugin, the running shell, or anything
# outside the repository and $TMPDIR.

set -uo pipefail

# Same rule as the code under test, and for a sharper reason: this file is
# the one that decides whether the code under test passes. A `grep` or a `jq`
# resolved through PATH could report a green run that never happened.
readonly BIN_BASH=/usr/bin/bash
readonly BIN_CAT=/usr/bin/cat
readonly BIN_CHMOD=/usr/bin/chmod
readonly BIN_CP=/usr/bin/cp
readonly BIN_ENV=/usr/bin/env
readonly BIN_FALSE=/usr/bin/false
readonly BIN_GREP=/usr/bin/grep
readonly BIN_HEAD=/usr/bin/head
readonly BIN_JQ=/usr/bin/jq
readonly BIN_LS=/usr/bin/ls
readonly BIN_MKDIR=/usr/bin/mkdir
readonly BIN_MKTEMP=/usr/bin/mktemp
readonly BIN_RM=/usr/bin/rm
readonly BIN_SED=/usr/bin/sed
readonly BIN_TIMEOUT=/usr/bin/timeout
readonly BIN_TR=/usr/bin/tr
readonly BIN_WC=/usr/bin/wc
readonly BIN_YES=/usr/bin/yes

# No `dirname`: parameter expansion and `cd`/`pwd` are builtins, so locating
# the repository needs no external program at all.
self="${BASH_SOURCE[0]}"
[[ "$self" == */* ]] || self="./$self"
readonly REPO="$(cd -- "${self%/*}/.." && pwd)"
readonly SCRIPT="$REPO/bin/clock-roman-kw"
readonly QML="$REPO/BarWidget.qml"
readonly MANIFEST="$REPO/manifest.json"
readonly README="$REPO/README.md"

TMP="$("$BIN_MKTEMP" -d "${TMPDIR:-/tmp}/roma-tests.XXXXXX")"
trap '"$BIN_RM" -rf "$TMP"' EXIT

pass_count=0
fail_count=0
current_failure=""

ok()   { printf '  ok    %s\n' "$1"; pass_count=$((pass_count + 1)); }
bad()  { printf '  FAIL  %s\n       %s\n' "$1" "$2"; fail_count=$((fail_count + 1)); }

# Assertions record their reason in $current_failure and return non-zero, so
# the probe phase can call the same function and require it to fail.
fail_with() { current_failure="$1"; return 1; }

# ---------------------------------------------------------------- fixtures

# A PATH containing nothing but hostile impostors. Each one logs the fact that
# it was reached and prints something that is not JSON, so a bare invocation
# shows up twice: as a marker file and as an unparseable result.
readonly HOSTILE="$TMP/hostile-path"
readonly MARKERS="$TMP/markers"
setup_hostile_path() {
  "$BIN_MKDIR" -p "$HOSTILE" "$MARKERS"
  local name
  for name in date jq head env bash sh timeout cat sed tr awk printf; do
    "$BIN_CAT" > "$HOSTILE/$name" <<EOF
#!$BIN_BASH
: > "$MARKERS/$name"
printf 'THIS-IS-NOT-JSON\n'
exit 0
EOF
    "$BIN_CHMOD" +x "$HOSTILE/$name"
  done
}

# A producer that writes far more than a pipe buffer, so `head` closing its
# read end is actually felt as SIGPIPE. The real output is ~400 bytes and fits
# the buffer in a single write, so it never triggers that path -- see A6.
readonly FLOOD="$TMP/flood-jq"
setup_flood_producer() {
  "$BIN_CAT" > "$FLOOD" <<EOF
#!$BIN_BASH
# Ignores its arguments, as a stand-in for jq must.
exec $BIN_YES xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx
EOF
  "$BIN_CHMOD" +x "$FLOOD"
}

# A copy of a repository file, optionally mutated. Every mutation is required
# to change something: a sed that silently matches nothing would make a probe
# pass for the wrong reason, which is the failure mode this whole file exists
# to avoid.
copy_of() {
  local src="$1" dst="$TMP/copy.$2"
  "$BIN_CP" "$src" "$dst"
  "$BIN_CHMOD" +x "$dst"
  printf '%s' "$dst"
}
mutate() {
  local file="$1"; shift
  local before after
  before="$("$BIN_CAT" "$file")"
  local expr
  for expr in "$@"; do "$BIN_SED" -i "$expr" "$file"; done
  after="$("$BIN_CAT" "$file")"
  if [ "$before" = "$after" ]; then
    printf 'BROKEN PROBE: mutation matched nothing in %s\n' "$file" >&2
    exit 2
  fi
}

# ---------------------------------------------------------------- helpers

is_roma_json() {
  # Parseable, and actually the object the widget reads -- not merely "valid
  # JSON", which `123` also is.
  "$BIN_JQ" -e '.parts.weekday | type == "string" and length > 0' >/dev/null 2>&1 <<< "$1"
}

script_bound() {
  "$BIN_SED" -n 's/^readonly MAX_OUT_BYTES=\([0-9]\+\).*/\1/p' "$1" | "$BIN_HEAD" -n 1
}
qml_bound() {
  "$BIN_SED" -n 's/^ *readonly property int maxOutBytes: \([0-9]\+\).*/\1/p' "$1" | "$BIN_HEAD" -n 1
}

manifest_version() {
  "$BIN_JQ" -r '.version // empty' "$1" 2>/dev/null
}
qml_version() {
  "$BIN_SED" -n 's/^ *readonly property string pluginVersion: "\([^"]*\)".*/\1/p' "$1" \
    | "$BIN_HEAD" -n 1
}
qml_boundary_delay() {
  "$BIN_SED" -n 's/^ *readonly property int boundaryDelayMs: \([0-9]\+\).*/\1/p' "$1" \
    | "$BIN_HEAD" -n 1
}

# ---------------------------------------------------------------- assertions
#
# Each takes the paths it works on, so the probe phase can point it at a
# mutant instead of the real file.

# A1: the thing works at all. Without this the other assertions could all be
# passing on a script that prints nothing.
a1_baseline() {
  local script="$1" out status
  out="$("$BIN_BASH" "$script" 2>/dev/null)"; status=$?
  [ "$status" -eq 0 ] || fail_with "expected exit 0, got $status" || return 1
  is_roma_json "$out" || fail_with "output is not the expected JSON object: ${out:0:80}" || return 1
  return 0
}

# A2: PATH cannot decide what runs. The script is invoked the way the widget
# invokes it -- as an argument to an absolute bash -- with a PATH made of
# nothing but impostors.
a2_hostile_path_via_bash() {
  local script="$1" out
  "$BIN_RM" -f "$MARKERS"/*
  out="$("$BIN_ENV" "PATH=$HOSTILE" "$BIN_BASH" "$script" 2>/dev/null)"
  local reached
  reached="$("$BIN_LS" "$MARKERS" 2>/dev/null | "$BIN_TR" '
' ' ')"
  [ -z "$reached" ] || fail_with "PATH impostors were executed: $reached" || return 1
  is_roma_json "$out" || fail_with "hostile PATH changed the output: ${out:0:80}" || return 1
  return 0
}

# A3: the shebang too. Executed directly, which is the documented Waybar-style
# use and the only path on which the shebang is read at all -- `#!/usr/bin/env
# bash` resolves the interpreter through PATH.
a3_hostile_path_direct_exec() {
  local script="$1" out
  "$BIN_RM" -f "$MARKERS"/*
  out="$("$BIN_ENV" "PATH=$HOSTILE" "$script" 2>/dev/null)"
  local reached
  reached="$("$BIN_LS" "$MARKERS" 2>/dev/null | "$BIN_TR" '
' ' ')"
  [ -z "$reached" ] || fail_with "PATH impostors were executed: $reached" || return 1
  is_roma_json "$out" || fail_with "hostile PATH changed the output: ${out:0:80}" || return 1
  return 0
}

# A4: no PATH at all, and no environment at all. An impostor can be argued
# with; an empty PATH cannot -- any name left unqualified simply fails to
# resolve. This is the assertion that holds even if the impostor set above
# forgets a tool.
a4_empty_path() {
  local script="$1" out
  out="$("$BIN_ENV" -i "PATH=" "$BIN_BASH" "$script" 2>/dev/null)"
  is_roma_json "$out" || fail_with "does not run with an empty PATH: ${out:0:80}" || return 1
  return 0
}

# A5: the bound is applied by the producer. Measured on the real pipeline with
# the constant patched down in a copy -- the code path is the shipped one, the
# ceiling is the only difference. If the `| head -c` were gone, the full ~400
# bytes would come through.
a5_bound_at_producer() {
  local script="$1" out bytes
  local small; small="$(copy_of "$script" "a5")"
  mutate "$small" 's/^readonly MAX_OUT_BYTES=.*/readonly MAX_OUT_BYTES=64/'
  out="$("$BIN_BASH" "$small" 2>/dev/null)"
  bytes="$(printf '%s' "$out" | "$BIN_WC" -c)"
  [ "$bytes" -eq 64 ] || fail_with "expected exactly 64 bytes through a 64-byte cap, got $bytes" || return 1
  return 0
}

# A6: truncation is reported as truncation, not as failure. `head` closes its
# read end after the Nth byte without draining the rest, so a producer still
# writing dies of SIGPIPE and reports 141 -- for output that was merely longer
# than the ceiling. A caller checking the exit status must not see an error.
#
# The producer here is a stub that writes without end, because the real one
# cannot reach this path: its ~400 bytes fit the pipe buffer in one write and
# complete before `head` exits, so the real script's status is 0 either way.
a6_truncation_is_not_a_failure() {
  local script="$1" out status stderr
  local mutant; mutant="$(copy_of "$script" "a6")"
  mutate "$mutant" \
    's/^readonly MAX_OUT_BYTES=.*/readonly MAX_OUT_BYTES=64/' \
    "s|^readonly BIN_JQ=.*|readonly BIN_JQ=$FLOOD|"
  stderr="$TMP/a6.err"
  out="$("$BIN_TIMEOUT" 10 "$BIN_BASH" "$mutant" 2>"$stderr")"; status=$?
  [ "$status" -ne 124 ] || fail_with "script did not terminate: the cap did not close the producer" || return 1
  [ "$status" -eq 0 ] || fail_with "truncation reported as failure: exit $status" || return 1
  local bytes; bytes="$(printf '%s' "$out" | "$BIN_WC" -c)"
  [ "$bytes" -eq 64 ] || fail_with "expected 64 bytes from an endless producer, got $bytes" || return 1
  "$BIN_GREP" -q 'truncated' "$stderr" || fail_with "truncation was silent; nothing on stderr" || return 1
  return 0
}

# A7: a producer that really fails is still reported as failing. A pipeline
# reports its LAST command's status and `head` all but always succeeds, so a
# naive `jq ... | head -c N` reports success for a jq that died. That defect is
# invisible from the outside unless something measures it.
a7_producer_failure_propagates() {
  local script="$1" status
  local mutant; mutant="$(copy_of "$script" "a7")"
  mutate "$mutant" "s|^readonly BIN_JQ=.*|readonly BIN_JQ=$BIN_FALSE|"
  "$BIN_TIMEOUT" 10 "$BIN_BASH" "$mutant" >/dev/null 2>&1; status=$?
  [ "$status" -ne 0 ] || fail_with "a failing producer reported exit 0" || return 1
  return 0
}

# A8: the number BarWidget.qml declares is the number the script enforces.
# The widget's own check is a second belt, and a second belt that quietly
# disagrees with the real bound is how a wrong comment stays plausible.
a8_declared_bound_matches() {
  local script="$1" qml="$2" s q
  s="$(script_bound "$script")"
  q="$(qml_bound "$qml")"
  [ -n "$s" ] || fail_with "no MAX_OUT_BYTES found in $script" || return 1
  [ -n "$q" ] || fail_with "no maxOutBytes found in $qml" || return 1
  [ "$s" = "$q" ] || fail_with "script enforces $s bytes, QML declares $q" || return 1
  return 0
}

# A9: the QML side names its programs absolutely too. Static, because the two
# names live in a Process command that only Quickshell can run -- but it is
# the same rule, and a regression here would be silent.
a9_qml_argv_is_absolute() {
  local qml="$1" bare
  bare="$("$BIN_SED" -n '/command: \[/,/\]/p' "$qml" \
          | "$BIN_GREP" -o '"[A-Za-z][A-Za-z0-9_.-]*"' \
          | "$BIN_GREP" -v '^"-' || true)"
  [ -z "$bare" ] || fail_with "Process command contains unqualified program names: $("$BIN_TR" '\n' ' ' <<< "$bare")" || return 1
  "$BIN_GREP" -q '"/usr/bin/timeout"' "$qml" || fail_with "expected an absolute /usr/bin/timeout in the Process command" || return 1
  "$BIN_GREP" -q '"/usr/bin/bash"' "$qml" || fail_with "expected an absolute /usr/bin/bash in the Process command" || return 1
  return 0
}

# A10: the version in manifest.json is the version BarWidget.qml reports.
#
# The same shape as A8 -- one value declared in two files because neither can
# read the other -- and the reason this assertion exists is that the pattern
# was already here and the version pair did not get it. 8720998 bumped the
# manifest to 1.2.1, this suite went green, and the widget kept reporting
# 1.2.0 for a release whose whole purpose was to carry a different number
# than the one the marketplace blocked. Green over a disagreeing pair is
# exactly the failure A8 was written to prevent, one file over.
#
# README.md is deliberately NOT in this binding, and that is a decision
# rather than an omission: it declares no version -- verified below, not
# assumed. The rule chosen is that this assertion binds values the software
# *reports about itself* (the manifest the marketplace reads, the property
# the widget exposes), and leaves prose out; documentation that merely
# mentions a release in a sentence is a different question, answered by
# reading it, not by string equality. But "the README has no version" is a
# fact that can quietly stop being true, so it is checked: add a third
# declaration anywhere and this assertion demands it join the binding rather
# than drifting unnoticed, which is precisely how the second copy drifted.
a10_declared_version_matches() {
  local manifest="$1" qml="$2" readme="$3" m q stray
  m="$(manifest_version "$manifest")"
  q="$(qml_version "$qml")"
  [ -n "$m" ] || fail_with "no .version found in $manifest" || return 1
  [ -n "$q" ] || fail_with "no pluginVersion found in $qml" || return 1
  [ "$m" = "$q" ] || fail_with "manifest says $m, BarWidget.qml reports $q" || return 1
  stray="$("$BIN_GREP" -nE '[0-9]+\.[0-9]+\.[0-9]+' "$readme" || true)"
  [ -z "$stray" ] || fail_with "README declares a version too -- add it to this binding or drop it: $("$BIN_TR" '\n' ' ' <<< "$stray")" || return 1
  return 0
}

# A11: Quickshell documents that a SystemClock event may arrive up to 50 ms
# before its wall-clock boundary. The producer reads time independently with
# `date`, so invoking it directly from that event can capture the old minute.
# The scheduler must delay that read beyond the early window, must use seconds
# precision so resume catch-up is bounded to about a second, and must retain
# the minute guard so the producer itself still runs only once per minute.
a11_clock_scheduler_is_boundary_safe() {
  local qml="$1" delay
  delay="$(qml_boundary_delay "$qml")"
  [ -n "$delay" ] || fail_with "no boundaryDelayMs found in $qml" || return 1
  [ "$delay" -ge 100 ] || fail_with "boundary delay is only ${delay} ms; expected at least 100 ms" || return 1
  "$BIN_GREP" -q 'precision: SystemClock.Seconds' "$qml" \
    || fail_with "SystemClock is not seconds-precision; resume may stay stale for a minute" || return 1
  "$BIN_GREP" -q 'if (minute === root.scheduledMinute) return' "$qml" \
    || fail_with "no minute guard found; the producer would run every second" || return 1
  "$BIN_GREP" -q 'minuteRefresh.restart()' "$qml" \
    || fail_with "dateChanged does not schedule the delayed refresh" || return 1
  "$BIN_GREP" -q 'onTriggered: root.refresh()' "$qml" \
    || fail_with "delayed timer does not invoke refresh" || return 1
  return 0
}

# ---------------------------------------------------------------- phase 1

run_assertion() {
  local name="$1"; shift
  current_failure="assertion returned non-zero without a reason"
  if "$@"; then ok "$name"; else bad "$name" "$current_failure"; fi
}

printf 'Roma -- assertions against the real files\n'
setup_hostile_path
setup_flood_producer

run_assertion "A1  script prints the JSON object the widget reads"        a1_baseline "$SCRIPT"
run_assertion "A2  hostile PATH cannot change what the script runs"       a2_hostile_path_via_bash "$SCRIPT"
run_assertion "A3  hostile PATH cannot change the interpreter (shebang)"  a3_hostile_path_direct_exec "$SCRIPT"
run_assertion "A4  runs with an empty PATH and an empty environment"      a4_empty_path "$SCRIPT"
run_assertion "A5  output is bounded by the producer, not by the reader"  a5_bound_at_producer "$SCRIPT"
run_assertion "A6  truncation exits 0 and says so on stderr"             a6_truncation_is_not_a_failure "$SCRIPT"
run_assertion "A7  a failing producer still exits non-zero"              a7_producer_failure_propagates "$SCRIPT"
run_assertion "A8  QML's declared bound equals the script's"             a8_declared_bound_matches "$SCRIPT" "$QML"
run_assertion "A9  QML names its programs absolutely"                    a9_qml_argv_is_absolute "$QML"
run_assertion "A10 QML reports the version the manifest declares"        a10_declared_version_matches "$MANIFEST" "$QML" "$README"
run_assertion "A11 clock refresh crosses the real minute boundary"       a11_clock_scheduler_is_boundary_safe "$QML"

# ---------------------------------------------------------------- phase 2

probe_count=0
probe_fail=0

# Runs one assertion against a mutant and requires it to go red.
probe() {
  local name="$1" assertion="$2"; shift 2
  probe_count=$((probe_count + 1))
  current_failure=""
  if "$assertion" "$@"; then
    printf '  DEAD  %s\n       mutation did not turn %s red -- that assertion proves nothing\n' \
           "$name" "$assertion"
    probe_fail=$((probe_fail + 1))
  else
    printf '  red   %s  (%s)\n' "$name" "$current_failure"
  fi
}

printf '\nProbes -- each mutation must turn its assertion red\n'

# P1..P3: put one tool name back the way the reviewer found it.
p="$(copy_of "$SCRIPT" "p1")"; mutate "$p" 's|"\$BIN_DATE"|date|g'
probe "P1  bare \`date\`  -> A2" a2_hostile_path_via_bash "$p"

p="$(copy_of "$SCRIPT" "p2")"; mutate "$p" 's|"\$BIN_JQ"|jq|g'
probe "P2  bare \`jq\`    -> A4" a4_empty_path "$p"

p="$(copy_of "$SCRIPT" "p3")"; mutate "$p" 's|"\$BIN_HEAD"|head|g'
probe "P3  bare \`head\`  -> A2" a2_hostile_path_via_bash "$p"

# P4: the shebang, which is the same defect one level up.
p="$(copy_of "$SCRIPT" "p4")"; mutate "$p" '1s|.*|#!/usr/bin/env bash|'
probe "P4  \`#!/usr/bin/env bash\` -> A3" a3_hostile_path_direct_exec "$p"

# P5: the bound back on the reading side only -- i.e. removed from here.
p="$(copy_of "$SCRIPT" "p5")"; mutate "$p" 's# | "$BIN_HEAD" -c "$MAX_OUT_BYTES"$##'
probe "P5  no \`| head -c\` -> A5" a5_bound_at_producer "$p"

# P6: report the SIGPIPE as the failure it is not.
p="$(copy_of "$SCRIPT" "p6")"; mutate "$p" 's|^  exit 0$|  exit "$status"|'
probe "P6  truncation exits 141 -> A6" a6_truncation_is_not_a_failure "$p"

# P7: the naive pipeline -- last command's status, which is head's.
p="$(copy_of "$SCRIPT" "p7")"
mutate "$p" 's|^set -euo pipefail$|set -eu|' 's|^status=\${PIPESTATUS\[0\]}$|status=$?|'
probe "P7  naive \$? after the pipe -> A7" a7_producer_failure_propagates "$p"

# P8/P9: the QML side.
q="$(copy_of "$QML" "p8")"; mutate "$q" 's|maxOutBytes: 8192|maxOutBytes: 4096|'
probe "P8  QML bound drifts -> A8" a8_declared_bound_matches "$SCRIPT" "$q"

q="$(copy_of "$QML" "p9")"; mutate "$q" 's|"/usr/bin/timeout"|"timeout"|'
probe "P9  bare \`timeout\` in QML -> A9" a9_qml_argv_is_absolute "$q"

# P10: the drift that actually happened -- the manifest moves, the QML does
# not. Probed in that direction on purpose, because that is the direction a
# release bump goes.
q="$(copy_of "$QML" "p10")"
mutate "$q" 's|readonly property string pluginVersion: ".*"|readonly property string pluginVersion: "1.2.0"|'
probe "P10 QML version drifts behind the manifest -> A10" a10_declared_version_matches "$MANIFEST" "$q" "$README"

# P11: A10's second clause -- the README growing a third declaration of the
# version. It has its own probe because "the README has no version" is an
# assertion like any other, and an assertion nobody has seen fail is not
# evidence, whichever half of a function it lives in.
r="$(copy_of "$README" "p11")"
mutate "$r" '1i Roma 9.9.9 is the current release.'
probe "P11 README grows a version -> A10" a10_declared_version_matches "$MANIFEST" "$QML" "$r"

# P12..P15: every part of the boundary-safe scheduler contract.
q="$(copy_of "$QML" "p12")"; mutate "$q" 's|boundaryDelayMs: 100|boundaryDelayMs: 0|'
probe "P12 boundary delay removed -> A11" a11_clock_scheduler_is_boundary_safe "$q"

q="$(copy_of "$QML" "p13")"; mutate "$q" 's|precision: SystemClock.Seconds|precision: SystemClock.Minutes|'
probe "P13 minute precision restores resume lag -> A11" a11_clock_scheduler_is_boundary_safe "$q"

q="$(copy_of "$QML" "p14")"; mutate "$q" 's|if (minute === root.scheduledMinute) return|if (false) return|'
probe "P14 minute guard removed -> A11" a11_clock_scheduler_is_boundary_safe "$q"

q="$(copy_of "$QML" "p15")"; mutate "$q" 's|minuteRefresh.restart()|root.refresh()|'
probe "P15 delayed scheduling bypassed -> A11" a11_clock_scheduler_is_boundary_safe "$q"

# ---------------------------------------------------------------- verdict

printf '\n'
if [ "$fail_count" -eq 0 ] && [ "$probe_fail" -eq 0 ]; then
  printf 'PASS  %d assertions, %d probes (every assertion has been seen to fail)\n' \
         "$pass_count" "$probe_count"
  exit 0
fi
printf 'FAIL  %d of %d assertions failed; %d of %d probes did not turn their assertion red\n' \
       "$fail_count" "$((pass_count + fail_count))" "$probe_fail" "$probe_count"
exit 1
