#!/bin/sh
# test/fault-lid.t - a REAL lid switch, through logind, into the ladder.
#
# FAULTS: lid-close-at-open, lid-close-at-sleep.
#
# WHY A REAL LID AND NOT `loginctl lock-session`. The bug these cells exist for
# (5bea063) was about what a LID does, and every test of that path so far used
# the SIGNAL rather than the CAUSE:
#
#   19:21:47  Lid closed (on AC)  ->  cross wake: sleep -> lock
#   19:22:47  OVERDUE sleep: seat idle 2725s against a 600s deadline
#   ...27 more, one a minute...
#   19:51:28  Lid opened                     <- the only thing that ended it
#
# logind answers a lid close with Session.Lock, `go` is DECLARATIVE and travels
# in whichever direction reaches its target, so from `sleep` it crossed `wake`
# and LIT THE PANEL. Lid shut, screen on, thirty minutes. `go <rung> atleast` is
# the fix, and this is the first test to drive it from an actual switch.
#
# WHAT IT TOOK TO GET HERE, because each piece silently holds the chain open:
#
#   a lockable session   `Class=greeter` CANNOT be locked: logind answers
#                        "Session does not support lock screen", so greetd's
#                        default slot is no use. Measured: `su -l` gives
#                        Class=user, and that one locks.
#   a reachable trigger  the unit rendered for root points into /root, which
#                        vig cannot read, so as vig it sits at `activating`
#                        for ever. /opt/vigilance is vig-readable.
#   lid policy = lock    the guest defaulted to HandleLidSwitch=suspend, so a
#                        synthetic lid close SUSPENDED the machine running the
#                        test. Very likely why this scenario hung the guest when
#                        it was first attempted and had to be set aside.
#
# AND THE FIRST CLOSE IS NOT ACTED ON. Measured, three in a row: logind logged
# four lid-closed events and only two "Locking sessions". The first produced
# nothing; every later one worked. The cause is logind's and is NOT explained
# here, so this PRIMES and then ASSERTS that priming worked, rather than letting
# a missed event read as a passing case.
set -eu
. "$(dirname "$0")/harness_lib"
. "$(dirname "$0")/session_lib"
session_init fault-lid

# THE PLUMBING IS SHARED (test/session_lib), because all three preconditions
# above are easy to get subtly wrong and a wrong one does not fail loudly: the
# signal simply never arrives, and "the machine did not move" is exactly what a
# passing lid-close-at-sleep looks like.
_cleanup() { lockable_stop; session_done; }
scratch_on_exit '_cleanup'

_vlog_at()    { wc -l 2>/dev/null < "$(lockable_log)" || echo 0; }
_vlog_since() {
  tail -n +$(( ${1:-0} + 1 )) "$(lockable_log)" 2>/dev/null || true
}
# The switch is a STATE, not an edge, so the device must stay alive across the
# measurement. uinject's own header says so and my first version ignored it: it
# held the lid 4s and asserted at 8s, against a lid already released.
_close_lid() {
  python3 "$HERE/test/uinject" lid close 14 >/dev/null 2>&1 &
  _cl=$!
  sleep 8
  kill "$_cl" 2>/dev/null || true
  wait "$_cl" 2>/dev/null || true
}

command -v python3 >/dev/null 2>&1 \
  || fail "no python3, so uinject cannot synthesise a lid switch and every case
below would assert against an event that never happened"
[ -c /dev/uinput ] || modprobe uinput >/dev/null 2>&1 || true
[ -c /dev/uinput ] || fail "no /dev/uinput; the lid cannot be injected here"
lockable_start

# --- PRIME, and assert the priming worked -----------------------------------
# The first close after the device first appears produces no lock (measured).
# Without this the first real case is testing a missed event, and "the machine
# did not move" is exactly what a passing lid-close-at-sleep looks like.
lockable_as "$LOCKABLE_V" force open >/dev/null 2>&1 || true
_p0=$(_vlog_at)
_close_lid
if [ "$(_vlog_at)" = "$_p0" ]; then
  # Expected on the first close; try once more before giving up.
  _p0=$(_vlog_at)
  _close_lid
fi
# THE EVIDENCE TRAVELS WITH THE VERDICT, because this precondition has now
# failed on a real substrate difference (it passes in the lean guest and fails
# in the xfce one, run concurrently against identical trees) and the bare
# sentence below could not say WHERE the chain broke. There are three distinct
# places, and only the journal tells them apart:
#
#   no "Lid closed"        udev or the injected device; logind never saw it
#   no "Locking sessions"  logind saw it and had nothing lockable to reach
#   both, but no log line  the trigger is not listening, which IS our bug
#
# Sessions are printed with it because a Class that cannot be locked is the
# documented way the second of those happens.
#
# AND ONE OF THOSE CAUSES IS NOT A FAILURE, which the xfce flavour is what
# taught us. A DESKTOP POWER MANAGER TAKES A BLOCK INHIBITOR on the lid switch
# and the power keys so it can implement its own policy, and logind then logs
# "Lid closed." and does nothing at all. Measured in the xfce guest, by reading
# the holder rather than inferring it:
#
#   handle-lid-switch is BLOCK-inhibited ... Held by: xfce4-power-manager
#
# CORRECTED: an earlier version of this comment named lightdm, which the xfce
# package set does pull in (xfce4-session Recommends light-locker, which Depends
# lightdm) and which was sitting in the session list, so it looked like the
# culprit. It is not; the holder was never read, only inferred from what else
# was running.
#
# So on that substrate there is no lid-to-logind-to-Lock chain to test, and no
# arrangement of vigilance would make one. The scenario DECLINES, naming the
# holder, rather than reporting a failure about a machine that is behaving
# exactly as its desktop configured it.
#
# NARROW ON PURPOSE: the decline is reachable ONLY when the inhibitor is
# demonstrated. A chain broken for any other reason still FAILS, because
# "the substrate could not host it" is otherwise the excuse that swallows the
# real bug this cell exists to catch.
if [ "$(_vlog_at)" = "$_p0" ]; then
  _bi=$(busctl get-property org.freedesktop.login1 /org/freedesktop/login1 \
    org.freedesktop.login1.Manager BlockInhibited 2>/dev/null || true)
  case $_bi in
    *handle-lid-switch*)
      skip_now uninhibited-lid-switch "handle-lid-switch is BLOCK-inhibited\
 here, so logind logs the close and never emits Session.Lock: there is no lid\
 chain to test. Held by: $(systemd-inhibit --list 2>/dev/null \
  | awk '/handle-lid-switch/ {print $1}' | tr '\n' ' ')" ;;
  esac
fi
[ "$(_vlog_at)" != "$_p0" ] || fail "two lid closes produced NOTHING in
vigilance's log, so the chain from switch to ladder is not connected on this
substrate and nothing below would be a test of vigilance.
--- logind on the lid (last 12) ---
$(journalctl -b --no-pager -n 400 2>/dev/null \
  | grep -iE 'lid (closed|opened)|locking sessions|power-switch' \
  | tail -12 || echo '(nothing about a lid in this boot)')
--- sessions ---
$(loginctl list-sessions --no-legend 2>&1 | head -8)
--- lid policy ---
HandleLidSwitch=$(busctl get-property org.freedesktop.login1 \
  /org/freedesktop/login1 org.freedesktop.login1.Manager HandleLidSwitch \
  2>&1 | head -1) BlockInhibited=$(busctl get-property \
  org.freedesktop.login1 /org/freedesktop/login1 \
  org.freedesktop.login1.Manager BlockInhibited 2>&1 | head -1)"

# --- 1. FAULT lid-close-at-open: it must DESCEND to lock --------------------
# The ordinary case, and the one the ladder should handle without drama: a lid
# close while the machine is awake is a request to secure the session.
lockable_as "$LOCKABLE_V" force open >/dev/null 2>&1 || true
[ "$(lockable_depth)" = open ] \
  || fail "fixture: depth is '$(lockable_depth)', not open"
_a0=$(_vlog_at)
_close_lid
# ASSERTED ON THE EDGE, NOT THE RESTING DEPTH, and the difference is not
# pedantry. Measured here: the lid crossed `lock` correctly and two seconds
# later the machine was back at `open`, because the provider started a locker,
# the locker could not survive on a headless guest, and its
# ExecStopPost=`vigilant go open` unwound the ladder. THAT IS CORRECT: it is
# the recovery locker-killed-while-locked exists to assert, so demanding a
# resting depth of `lock` here would fail this cell over another cell's
# behaviour, and the log is the durable record of what the lid actually did.
printf '%s\n' "$(_vlog_since "$_a0")" | grep -q 'cross lock: open -> lock' \
  || fail "a REAL lid close at the open rung did not cross the lock edge. The
lid is a request to secure the session, and this is the one path a user notices
immediately. Log said:
$(_vlog_since "$_a0" | head -5)"

# --- 2. FAULT lid-close-at-sleep: it must NOT be RAISED ---------------------
# THE BUG ITSELF. `go` is declarative, so answering a security request from a
# DEEPER rung used to travel upward: lid shut, panel lit, thirty minutes, and
# nothing to bring it down because a lid switch is not seat input to the
# compositor so swayidle never saw a resume.
# THE SLEEP FIXTURE FAILED TWICE IN FULL VM RUNS and never alone (10c4c07:
# depth stayed open; 3d48f3b: a locker was still up 15s after case 1). Not
# yet attributed, so it prints what it saw rather than guessing again.
_fx_diag() {
  printf '%s\n' "--- screen-lock.service: $(lockable_as systemctl --user \
    is-active screen-lock.service 2>&1)" "--- lockers:" \
    "$(for _p in $(pgrep -x swaylock 2>/dev/null); do
         printf '%s ppid=%s uid=%s cg=%s\n' "$_p" \
           "$(ps -o ppid= -p "$_p" | tr -d ' ')" \
           "$(ps -o uid= -p "$_p" | tr -d ' ')" \
           "$(cut -d: -f3 "/proc/$_p/cgroup" 2>/dev/null)"
       done)" "--- force sleep said: $_fx_out" "--- log tail:" \
    "$(tail -12 "$(lockable_log)" 2>/dev/null)"
}
_fx_out=$(lockable_as "$LOCKABLE_V" force sleep 2>&1) || :
[ "$(lockable_depth)" = sleep ] \
  || fail "fixture: depth is '$(lockable_depth)', not sleep
$(_fx_diag)"
_b0=$(_vlog_at)
_close_lid
[ "$(lockable_depth)" = sleep ] || fail "A REAL LID CLOSE RAISED THE MACHINE
from sleep to '$(lockable_depth)'. That is the 5bea063 bug: the panel lights
with the lid shut, and a lid switch is not seat input, so nothing brings it
back down. Log:
$(_vlog_since "$_b0" | head -4)"

# AND IT SAID SO. A security request that was refused must not vanish: the
# audit tier reconciles a lid event against this line, and without it every
# lid-close on a sleeping box reads as an unhandled event.
printf '%s\n' "$(_vlog_since "$_b0")" | grep -q 'deeper than' \
  || fail "the machine correctly stayed at sleep and never recorded WHY. A
declined security request that leaves no trace is indistinguishable from a lid
close nobody noticed. Log:
$(_vlog_since "$_b0" | head -4)"
printf '%s\n' "$(_vlog_since "$_b0")" | grep -q 'cross wake' \
  && fail "the log records crossing 'wake' from a lid close, which is the exact
ascent that lit the panel for thirty minutes" || :

pass
