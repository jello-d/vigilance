#!/bin/sh
# test/session-dark.t - DPMS as the primary darkener, and its way back, on a
# real compositor with a real keypress.
#
# WHAT THIS CLOSES. `dpms` powers outputs off at a dark rung and `wake-arm`
# arms a keypress waker beside it, because on wlroots nothing but an external
# client turns an output back on. The stub tier proves their shapes with
# recorders; this drives the REAL wlopm, the REAL swayidle (under its
# `vigilance-wake` name) and the REAL runner, in the machine-scope,
# greeter-shaped wiring an integrator ships (04-wake-arm, 05-dpms).
#
# THE FAILURE IT GUARDS, measured on dragonfly 2026-12-28: a hand-run
# `go sleep` powered the panel off with nothing listening, because swayidle
# runs its `resume` only after its OWN timeout fired. Every keypress went to
# the locker and the box was rebooted for a screen.
#
# TWO COMPOSITORS, because they answer different questions:
#
#   1. the tier's own sway (headless, no input devices): the dark crossing,
#      the waker armed beside it and named apart from the idle timer, its
#      1s idle observed, and the display-on key bringing everything back.
#   2. a sway of this test's own with a LIBINPUT backend, fed by `uinject`:
#      a synthetic key press reaches the compositor, the waker's resume
#      crosses `wake` (src=wake-arm), and the outputs come back on.
#
# THE INSTRUMENT IS INDEPENDENT OF THE HOOK: output power is read with swaymsg,
# not wlopm, which is what `dpms` itself uses.
set -eu
. "$(dirname "$0")/harness_lib"
. "$(dirname "$0")/session_lib"
session_init session-dark
require compositor uinput
for _t in swaymsg wlopm setsid; do
  command -v "$_t" >/dev/null 2>&1 || fail "$_t is absent; the guest's
package list has regressed and dpms or wake-arm would decline on the tool"
done
swaymsg -t get_version >/dev/null 2>&1 || fail "swaymsg cannot reach the
tier's sway (SWAYSOCK=${SWAYSOCK:-<unset>}), so every off below would be a
decline"

MACHINE=/etc/vigilance/hooks
_restore=
_psway=
_uin=

_wakers() {   # -> pids whose comm is vigilance-wake, one per line
  for _p in /proc/[0-9]*; do
    [ "$(cat "$_p/comm" 2>/dev/null)" = vigilance-wake ] && echo "${_p#/proc/}"
  done
  :
}

_cleanup() {
  # EVERY WIRE THIS TEST MADE, removed: the machine scope is shared with the
  # guest's other scenarios.
  for _p in $_restore; do rm -f "$_p" 2>/dev/null || true; done
  for _p in $(_wakers); do kill -KILL "$_p" 2>/dev/null || true; done
  [ -z "$_uin" ] || kill "$_uin" 2>/dev/null || true
  [ -z "$_psway" ] || kill "$_psway" 2>/dev/null || true
  swaymsg "output * power on" >/dev/null 2>&1 || true
  session_done
}
trap "_cleanup; rm -rf $_T_LITERAL" EXIT INT TERM HUP

_mwire() {   # <edge> <tier> <hook> <order>
  _md=$MACHINE/$1$2.d
  mkdir -p "$_md"
  [ -f "$PLUGINS/hooks/$3" ] || fail "no shipped hook named '$3'"
  ln -sf "$PLUGINS/hooks/$3" "$_md/$4-$3"
  _restore="$_restore $_md/$4-$3"
}
for _e in sleep wake; do
  for _k in '' .verify; do
    _mwire "$_e" "$_k" wake-arm 04
    _mwire "$_e" "$_k" dpms 05
  done
done

_power() {   # -> on|off|unknown for the first output, read from sway
  # `power` is sway's field since 1.8; `dpms` is the older name for it.
  swaymsg -t get_outputs 2>/dev/null | tr ',' '\n' \
    | awk '/"power"|"dpms"/ { print ($0 ~ /true/) ? "on" : "off"; f = 1
                             exit }
           END { if (!f) print "unknown" }'
}

# A GREETER-SHAPED CONTEXT, as session-greeter.t builds it: no user tree,
# the machine scope only, and the rung initialised at `lock`.
_rd=${VIGILANCE_RUN_DIR:-${XDG_RUNTIME_DIR:-/tmp}/vigilance}
rm -f "$_rd/depth" 2>/dev/null || true
VIGILANCE_HOOK_ROOT=$T/no-such-user-tree
VIGILANCE_MACHINE_HOOKS=$MACHINE
VIGILANCE_INITIAL_DEPTH=lock
VIGILANCE_RUN_DIR=$_rd
export VIGILANCE_HOOK_ROOT VIGILANCE_MACHINE_HOOKS VIGILANCE_INITIAL_DEPTH
export VIGILANCE_RUN_DIR
[ "$(depth)" = lock ] || fail "fixture: depth is '$(depth)', not lock"

swaymsg "output * power on" >/dev/null 2>&1 || true
[ "$(_power)" = on ] || fail "fixture: the output reads '$(_power)' before
the descent, so an off afterwards would prove nothing"

# --- 1. a hand-run `go sleep` powers the output off and arms a waker -------
_rc=0
VIGILANCE_SOURCE=manual "$VIGILANT" go sleep >>"$T/out" 2>>"$T/stderr" \
  || _rc=$?
[ "$_rc" = 0 ] || { cat "$T/stderr" >&2; fail "go sleep exited $_rc"; }
[ "$(_power)" = off ] || fail "THE OUTPUT DID NOT POWER OFF at sleep; sway
reads '$(_power)'. dpms is the primary darkener and it did nothing"
_w=$(_wakers)
[ -n "$_w" ] || fail "no vigilance-wake process after a dark crossing: the
screen is off and nothing is listening for the keypress that would wake it"
[ "$(printf '%s\n' "$_w" | wc -l)" = 1 ] || fail "more than one waker: $_w"
[ "$(basename "$(readlink "/proc/$_w/exe")")" = swayidle ] || fail "the
waker (pid $_w) is not a swayidle"
# NAMED APART FROM THE IDLE TIMER: everything that finds "the" swayidle by
# name (swayidle-mgr stop, report, the integrator's argv restart) must miss it.
for _p in $(pgrep -x swayidle 2>/dev/null || true); do
  [ "$_p" != "$_w" ] || fail "pgrep -x swayidle finds the waker"
done

# --- 2. and it is VERIFIED once its 1s of idle has passed ------------------
# A headless compositor is permanently idle, so the stamp must come.
_vok() { "$VIGILANT" verify sleep >"$T/vout" 2>&1; }
await 10 _vok || { cat "$T/vout" >&2; fail "verify sleep never passed with a
waker armed and a compositor permanently idle"; }

# --- 3. the display-on key brings it back and disarms the waker -----------
VIGILANCE_SOURCE=manual "$VIGILANT" go lock atmost >>"$T/out" \
  2>>"$T/stderr" || fail "go lock atmost failed from sleep"
[ "$(depth)" = lock ] || fail "depth is '$(depth)' after the ascent"
[ "$(_power)" = on ] || fail "the output stayed off after the ascent"
sleep 0.3
[ -z "$(_wakers)" ] || fail "the wake edge left a waker running: $(_wakers)"
"$VIGILANT" verify wake >"$T/vout" 2>&1 || { cat "$T/vout" >&2
  fail "verify wake failed after the ascent"; }

# --- THE 2026-12-29 RESUME: a wake with no WAYLAND_DISPLAY -----------------
# vigilance-resume is a system unit run as the user, with XDG_RUNTIME_DIR and
# no WAYLAND_DISPLAY. dpms then could not reach the compositor, called that
# "nothing to bring back", and `lock` was recorded over a powered-off panel.
# The hooks now find the socket themselves; this is the unit's environment.
VIGILANCE_SOURCE=manual "$VIGILANT" go sleep >>"$T/out" 2>>"$T/stderr" \
  || fail "the second go sleep failed"
[ "$(_power)" = off ] || fail "fixture: the second sleep did not power off"
_rc=0
env -u WAYLAND_DISPLAY VIGILANCE_SOURCE=resume "$VIGILANT" go lock atmost \
  >>"$T/out" 2>>"$T/stderr" || _rc=$?
[ "$_rc" = 0 ] || { tail -5 "$T/stderr" >&2; fail "the resume-shaped wake
exited $_rc"; }
[ "$(_power)" = on ] || { logsince >&2; fail "A WAKE WITHOUT WAYLAND_DISPLAY
LEFT THE OUTPUT OFF: the resume unit's environment, the incident itself"; }

# --- AND A DARK PANEL UNDER A LIT RECORD IS REPAIRED BY A DECLINE ----------
# Something outside vigilance switches the output off at `lock`; the next
# restore request declines (already at lock), verifies, finds it, relights.
swaymsg "output * power off" >/dev/null 2>&1 || true
[ "$(_power)" = off ] || fail "fixture: swaymsg could not power the output off"
VIGILANCE_AUDIT_SETTLE=0 VIGILANCE_SOURCE=manual "$VIGILANT" go lock atmost \
  >>"$T/out" 2>>"$T/stderr" || fail "the repairing decline exited non-zero"
[ "$(_power)" = on ] || { logsince >&2; fail "a restore request at 'lock'
over a powered-off output declined without relighting it"; }
said "REPAIRED at 'lock' (declined request src=manual)" || { logsince >&2
  fail "the relight was not logged as REPAIRED"; }

# --- 4. A REAL KEYPRESS, through a compositor that reads input -------------
_px=$T/xrd
mkdir -p "$_px"; chmod 700 "$_px"
: > "$T/sway.conf"
( exec env -u SWAYSOCK -u WAYLAND_DISPLAY XDG_RUNTIME_DIR="$_px" \
    LIBSEAT_BACKEND=noop WLR_BACKENDS=headless,libinput \
    WLR_RENDERER=pixman WLR_HEADLESS_OUTPUTS=1 \
    sway -c "$T/sway.conf" >"$T/psway.log" 2>&1 ) &
_psway=$!
_psock() { ls "$_px"/wayland-? >/dev/null 2>&1 && ls "$_px"/sway-ipc.* \
  >/dev/null 2>&1; }
await 15 _psock || { tail -20 "$T/psway.log" >&2; fail "a sway with a
libinput backend never came up"; }
WAYLAND_DISPLAY=$(ls "$_px"/wayland-? | head -1)
SWAYSOCK=$(ls "$_px"/sway-ipc.* | head -1)
export WAYLAND_DISPLAY SWAYSOCK
[ "$(_power)" = on ] || fail "fixture: the private sway's output reads
'$(_power)' before the descent"

LOG_FROM=$(wc -l < "$LOG" 2>/dev/null || echo 0)
VIGILANCE_SOURCE=manual "$VIGILANT" go sleep >>"$T/out" 2>>"$T/stderr" \
  || fail "go sleep failed against the libinput sway"
[ "$(_power)" = off ] || fail "the libinput sway's output did not power off"
await 10 _vok || { cat "$T/vout" >&2; fail "the waker never armed its resume
against the libinput sway"; }

# THE KEYPRESS. The device is created, given time for libinput's hotplug,
# then tapped once; uinject holds it alive briefly and exits.
python3 "$HERE/test/uinject" key 1 4 1.5 >"$T/uinject.log" 2>&1 &
_uin=$!
_woke() { said 'cross wake: sleep -> lock src=wake-arm'; }
await 15 _woke || { logsince >&2; tail -20 "$T/psway.log" >&2
  fail "A KEYPRESS DID NOT WAKE THE SCREEN: no wake crossing from the waker.
This is the stranding wake-arm exists to prevent"; }
[ "$(depth)" = lock ] || fail "depth is '$(depth)' after the keypress wake"
_on() { [ "$(_power)" = on ]; }
await 5 _on || fail "the keypress crossed wake but the output reads
'$(_power)'"
sleep 0.5
[ -z "$(_wakers)" ] || fail "the waker outlived its own resume: $(_wakers)"

pass
