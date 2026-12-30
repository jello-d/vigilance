#!/bin/sh
# test/relight.t - trust, but verify: a record is never stood on unchecked.
#
# THE INCIDENT (2026-12-29). A resume crossed `wake` while its power-on hook
# could not reach the compositor and declined, so the record said `lock` over
# a panel still powered off. Every restore request after that (the keypress
# waker, swayidle's resume, the display-on key pressed eleven times) declined
# against the record, and the standing recheck found the drift and only logged
# it. This file drives that exact sequence against a stand-in panel and
# asserts each layer that now answers it:
#
#   - the crossing says what its act tier did (`acted wake: ... n/a`)
#   - a declined request VERIFIES the rung, and repairs a lit one in place
#   - the display-on key at `open` repairs too (a shallower decline)
#   - a repair straight after a crossing is UNSETTLED, not drift
#   - a DARK rung's drift is re-darkened only when nobody touched it since
#   - the standing recheck repairs a lit rung through cmd_go (src=recheck)
#   - a repair that does not take notifies no hook failure of its own
#   - a record of `open` over our running locker is re-recorded as `lock`
#
# THE PANEL is a file: `on` or `off`. wake.d drives it on unless BROKEN
# exists (then it declines, 78, the shape of dpms with no socket); sleep.d
# drives it off. The verify hooks read it back.
set -eu
. "$(dirname "$0")/harness_lib"
. "$(dirname "$0")/scenario_lib"
scenario_init relight

PANEL=$T/panel
BROKEN=$T/broken
LOG=$VIGILANCE_LOG
echo on > "$PANEL"

_mk() {   # <dir> <name> <body>
  mkdir -p "$VIGILANCE_HOOK_ROOT/$1"
  printf '#!/bin/sh\n%s\n' "$3" > "$VIGILANCE_HOOK_ROOT/$1/$2"
  chmod +x "$VIGILANCE_HOOK_ROOT/$1/$2"
}
_mk wake.d 05-power "[ -e '$BROKEN' ] && exit 78
echo on > '$PANEL'; echo wake >> '$T/wakes'"
_mk sleep.d 05-power "echo off > '$PANEL'"
_lit='[ "$(cat '"'$PANEL'"')" = on ] || { echo "panel is off" >&2; exit 1; }'
_dark='[ "$(cat '"'$PANEL'"')" = off ] || { echo "panel is on" >&2; exit 1; }'
_mk lock.verify.d 05-panel "$_lit"
_mk unlock.verify.d 05-panel "$_lit"
_mk sleep.verify.d 05-panel "$_dark"
_mk alert.d 10-sink "printf '%s|%s\n' \"\$1\" \"\$2\" >> '$T/alerts'"
: > "$T/alerts"; : > "$T/wakes"

_said() { grep -qF -- "$1" "$LOG"; }
_lines() { grep -cF -- "$1" "$LOG" 2>/dev/null || true; }

# --- 1. the incident: a wake whose power-on declined ----------------------
go lock; go sleep
[ "$(cat "$PANEL")" = off ] || fail "fixture: sleep did not darken the panel"
touch "$BROKEN"
VIGILANCE_SOURCE=resume go lock atmost
expect_depth lock
[ "$(cat "$PANEL")" = off ] || fail "fixture: the broken wake lit the panel"
_said "acted wake: 0 done, 1 n/a: 05-power" || fail "the wake crossing did
not say its act tier did nothing: a clean-looking 'cross wake' over a dark
panel is exactly how the incident read in the log
$(tail -5 "$LOG")"

# --- 2. a declined restore request verifies, and repairs in place ---------
rm -f "$BROKEN"
: > "$T/wakes"
VIGILANCE_AUDIT_SETTLE=0 VIGILANCE_SOURCE=wake-arm go lock atmost
expect_depth lock
[ "$(cat "$PANEL")" = on ] || fail "a restore request at 'lock' over a dark
panel declined without repairing it; this is the keypress the incident lost
$(tail -6 "$LOG")"
_said "DRIFT at 'lock' (declined request src=wake-arm)" || fail "the drift
the decline found was not logged"
_said "REPAIRED at 'lock' (declined request src=wake-arm): re-asserted 'wake'" \
  || fail "the repair was not logged with what it re-asserted"
grep -q '^drift-repaired|' "$T/alerts" || fail "a repaired drift raised no
alert; a repair hides a bug somewhere, and a human must hear of it"
[ "$(wc -l < "$T/wakes" | tr -d ' ')" = 1 ] || fail "the repair ran the wake
act tier $(wc -l < "$T/wakes" | tr -d ' ') times, not once"
! grep -q 'cross wake: lock' "$LOG" || fail "the repair MOVED the ladder"

# ...and a decline over a healthy rung says it checked.
VIGILANCE_SOURCE=wake-arm go lock atmost
_said "VERIFIED at 'lock' (declined request src=wake-arm): verify lock: ok" \
  || fail "a decline over a healthy rung left no verdict; 'nothing to do'
must say what it checked, or it is the old blind trust"

# --- 3. the display-on key at `open` (a shallower decline) ----------------
VIGILANCE_SOURCE=locker-exit go open
echo off > "$PANEL"
: > "$T/alerts"
VIGILANCE_AUDIT_SETTLE=0 VIGILANCE_SOURCE=manual go lock atmost
expect_depth open
[ "$(cat "$PANEL")" = on ] || fail "the display-on key at 'open' did not
bring a dark panel back: the eleven presses of the incident"
_said "REPAIRED at 'open' (declined request src=manual)" || fail "the repair
at 'open' was not logged"

# --- 4. straight after a crossing: UNSETTLED, still relit, no alert -------
go lock
echo off > "$PANEL"
: > "$T/alerts"
VIGILANCE_AUDIT_SETTLE=600 VIGILANCE_SOURCE=input go lock atmost
_said "UNSETTLED at 'lock' (declined request src=input" || fail "a drift
found seconds after a crossing was not named UNSETTLED"
[ "$(cat "$PANEL")" = on ] || fail "an UNSETTLED decline did not relight;
the repair is harmless, so withholding it only prolongs a dark screen"
[ ! -s "$T/alerts" ] || fail "an UNSETTLED finding alerted: $(cat \
"$T/alerts")"

# --- 5. a DARK rung's drift: repaired only when NOBODY touched it ---------
# A lit panel at `sleep` wears an OLED out, so it is re-darkened, but only on
# evidence: the idle clock must cover the rung's whole age. A record can lead
# the machine, and re-darkening a stale `sleep` would blank a user.
_mk sleep.d 05-power "echo off > '$PANEL'; echo sleep >> '$T/sleeps'"
_idle() {   # <seconds | none> -> the idle clock this case reads
  rm -rf "$VIGILANCE_HOOK_ROOT/idle.d"
  [ "$1" = none ] && return 0
  _mk idle.d 10-src "echo $1"
}

# 5a. no idle clock at all: reported, left alone
go sleep
echo on > "$PANEL"
: > "$T/wakes"; : > "$T/sleeps"
_idle none
VIGILANCE_AUDIT_SETTLE=0 VIGILANCE_SOURCE=logind go lock atleast
expect_depth sleep
_said "DRIFT at 'sleep' (declined request src=logind)" || fail "a lit panel
at 'sleep' found by a declined lid close was not logged as drift"
_said "no idle clock can say nobody touched the machine" || fail "with no
idle clock the dark-rung drift did not say why it was left alone"
[ ! -s "$T/wakes" ] && [ ! -s "$T/sleeps" ] || fail "with no idle evidence a
dark rung's drift ran an act tier"
[ "$(cat "$PANEL")" = on ] || fail "a dark rung was re-darkened with no
evidence that nobody was using the machine"

# 5b. input SINCE the rung was entered: someone may be using it
sleep 2
_idle 1
VIGILANCE_AUDIT_SETTLE=0 VIGILANCE_SOURCE=logind go lock atleast
_said "not repaired: input 1s ago, after 'sleep' was entered" || fail "input
since the dark rung was entered did not stop the re-darkening, or was not
said: $(tail -3 "$LOG")"
[ "$(cat "$PANEL")" = on ] || fail "a dark rung was re-darkened over input
seen after it was entered: that blanks somebody using the machine"

# 5c. UNTOUCHED since entry: re-darkened in place, the way back armed first
_idle 99999
: > "$T/alerts"
VIGILANCE_AUDIT_SETTLE=0 VIGILANCE_SOURCE=logind go lock atleast
expect_depth sleep
[ "$(cat "$PANEL")" = off ] || fail "a lit panel at 'sleep', untouched since
the rung was entered, was not re-darkened: the screen wears itself out
$(tail -4 "$LOG")"
_said "REPAIRED at 'sleep' (declined request src=logind): re-asserted 'sleep'" \
  || fail "the re-darkening was not logged as REPAIRED"
grep -q '^drift-repaired|' "$T/alerts" || fail "a re-darkened screen raised
no drift-repaired alert"
[ ! -s "$T/wakes" ] || fail "re-darkening ran the wake act tier"
_idle none

# --- 6. the standing recheck repairs a lit rung, through cmd_go -----------
VIGILANCE_SOURCE=input go lock atmost
VIGILANCE_SOURCE=locker-exit go open
"$VIGILANT" enforce >/dev/null 2>>"$T/stderr" || true
echo off > "$PANEL"
: > "$T/alerts"
"$VIGILANT" enforce >/dev/null 2>>"$T/stderr" || true
[ "$(cat "$PANEL")" = on ] || fail "the standing recheck found a dark panel
at 'open' and did not repair it
$(tail -8 "$LOG")"
_said "REPAIRED at 'open' (declined request src=recheck)" || fail "the
recheck's repair did not go through cmd_go as src=recheck"
grep -q '^drift-repaired|' "$T/alerts" || fail "the recheck's repair raised
no drift-repaired alert"
! grep -q '^drift|' "$T/alerts" || fail "a REPAIRED drift was also alerted
as unrepaired drift"

# ...and the first verdict after a rung change is logged even when ok.
VIGILANCE_SOURCE=manual go lock
"$VIGILANT" enforce >/dev/null 2>>"$T/stderr" || true
_said "VERIFIED at 'lock' (first check since it was entered)" || fail "the
recheck's first verdict on a new rung left no record; 'no failure logged'
cannot then be told from 'never checked'"

# ...and the recheck repairs a DARK rung the same way, through `atleast`.
_mk idle.d 10-src "echo 99999"
VIGILANCE_SOURCE=manual go sleep
"$VIGILANT" enforce >/dev/null 2>>"$T/stderr" || true
echo on > "$PANEL"
: > "$T/alerts"
"$VIGILANT" enforce >/dev/null 2>>"$T/stderr" || true
[ "$(cat "$PANEL")" = off ] || fail "the standing recheck found a lit panel
at 'sleep', untouched since, and did not re-darken it
$(tail -6 "$LOG")"
_said "REPAIRED at 'sleep' (declined request src=recheck)" || fail "the
recheck's dark repair did not go through cmd_go as src=recheck"
expect_depth sleep

# --- 6. a repair that does not take: no hook alerts ------------------------
# The repair's own verify fails too, and its hook alerts are deferred to the
# verdict: the standing recheck's drift alert is the one thing a human hears.
touch "$BROKEN"
VIGILANCE_SOURCE=resume go lock atmost
expect_depth lock
: > "$T/alerts"
VIGILANCE_AUDIT_SETTLE=0 VIGILANCE_SOURCE=wake-arm go lock atmost
_said "STILL-DRIFTED at 'lock' (declined request src=wake-arm)" || fail \
"fixture: a broken wake should leave the repair still drifted
$(tail -6 "$LOG")"
! grep -q '^hook-failed|' "$T/alerts" || fail "a repair that did not take
notified its verify's hook failures, ahead of the recheck's verdict:
$(cat "$T/alerts")"
rm -f "$BROKEN"

# --- 7. a record of `open` over a locker still up: re-recorded as `lock` --
# 2026-12-30: a stray locker-exit crossed to `open` while swaylock held the
# session, and the recheck logged DRIFT for half an hour over a lit screen.
echo on > "$PANEL"
: > "$T/locks"
_mk unlock.verify.d 06-locker "[ ! -e '$T/locker' ] || { echo 'a locker is \
still running' >&2; exit 1; }"
VIGILANCE_SOURCE=locker-exit go open
expect_depth open
touch "$T/locker"
# 7-. with no lock provider wired (a greeter), a locker is not ours: `open`
# stands.
VIGILANCE_LOCKER_UP=1 VIGILANCE_AUDIT_SETTLE=0 VIGILANCE_SOURCE=recheck \
  go open atmost
expect_depth open
_mk lock.d 10-locker "echo lock >> '$T/locks'"
: > "$T/locks"
# 7a. inside the settle window a real unlock's locker may still be going:
# not re-recorded.
VIGILANCE_LOCKER_UP=1 VIGILANCE_SOURCE=manual go open atmost
expect_depth open
[ ! -s "$T/locks" ] || fail "a locker seen just after an unlock was taken
for a lock: a real unlock's locker takes a moment to exit"
# 7b. settled, and our locker is up: the record is wrong, not the machine.
: > "$T/alerts"
VIGILANCE_LOCKER_UP=1 VIGILANCE_AUDIT_SETTLE=0 VIGILANCE_SOURCE=recheck \
  go open atmost
expect_depth lock
_said "OUR LOCKER IS STILL UP at 'open'" || fail "the re-record was not said
$(tail -6 "$LOG")"
[ "$(wc -l < "$T/locks" | tr -d ' ')" = 1 ] || fail "re-recording 'lock'
ran the lock edge $(wc -l < "$T/locks" | tr -d ' ') times, want 1"
grep -q '^drift-repaired|' "$T/alerts" || fail "a record corrected over a
running locker raised no alert; something crossed unlock that should not have"
# 7d. AT `lock` a running locker is the rung itself: a dark panel there is
# relit, as ever, never "re-recorded".
echo off > "$PANEL"
VIGILANCE_LOCKER_UP=1 VIGILANCE_AUDIT_SETTLE=0 VIGILANCE_SOURCE=wake-arm \
  go lock atmost
[ "$(cat "$PANEL")" = on ] || fail "a dark panel at 'lock' with its locker up
was not relit
$(tail -6 "$LOG")"
# 7c. after a REAL unlock (no locker), `open` stands, and drift there (a
# dark panel) is relit, never answered by locking.
rm -f "$T/locker"
VIGILANCE_SOURCE=locker-exit go open
: > "$T/locks"
echo off > "$PANEL"
VIGILANCE_LOCKER_UP=0 VIGILANCE_AUDIT_SETTLE=0 VIGILANCE_SOURCE=manual \
  go open atmost
expect_depth open
[ ! -s "$T/locks" ] || fail "with no locker up, a drifted 'open' locked"
[ "$(cat "$PANEL")" = on ] || fail "a dark panel at 'open' was not relit"

pass "declines verify; lit relit; dark re-darkened only when untouched"
