#!/bin/sh
# test/session-lock-dark.t - ENSURE IT IS LOCKED, whatever the screen's power.
#
# THE QUESTION (2026-12-29, dragonfly). A manual lock at `open`, with the
# panel powered off behind the record's back, timed out twice in 10-swaylock
# (rc=124) and the next request found NO locker up: a lock that did not
# happen. The guess was that swaylock never finishes locking an output that
# is powered off. A lock must not depend on the screen being on, so this
# asks the real provider to lock with every output off, on a real sway.
set -eu
. "$(dirname "$0")/harness_lib"
. "$(dirname "$0")/session_lib"
session_init session-lock-dark
require compositor

for _t in swaymsg wlopm swaylock; do
  command -v "$_t" >/dev/null 2>&1 || fail "$_t is absent from the guest"
done
_cleanup() {
  swaymsg "output * power on" >/dev/null 2>&1 || true
  session_done
}
trap "_cleanup; rm -rf $_T_LITERAL" EXIT INT TERM HUP

_power() {   # -> on|off|unknown for the first output, read from sway
  swaymsg -t get_outputs 2>/dev/null | tr ',' '\n' \
    | awk '/"power"|"dpms"/ { print ($0 ~ /true/) ? "on" : "off"; f = 1
                             exit }
           END { if (!f) print "unknown" }'
}

wire lock '' systemd-locker
wire lock .verify locker-up

swaymsg "output * power off" >/dev/null 2>&1 || true
[ "$(_power)" = off ] || fail "fixture: the output reads '$(_power)' after a
power off, so a lock afterwards would not test the dark case"

_rc=0
VIGILANCE_SOURCE=manual "$VIGILANT" go lock >>"$T/out" 2>>"$T/stderr" \
  || _rc=$?
_said_to=0
said "HOOK TIMED OUT" && _said_to=1
await 10 locker_up || { logsince >&2; fail "WITH EVERY OUTPUT POWERED OFF, NO
LOCKER CAME UP (go lock rc=$_rc, provider timed out: $_said_to). A lock must
not depend on the screen being on; this is the 2026-12-29 failure"; }
[ "$_rc" = 0 ] || { logsince >&2; fail "go lock exited $_rc with outputs off,
although a locker is running"; }
[ "$_said_to" = 0 ] || { logsince >&2; fail "the lock provider timed out with
outputs off, although a locker came up"; }

# --- ...and ENSURE IT CAN BE UNLOCKED: the dark output is drift, repaired ---
# A locker nobody can see is not unlockable. At `lock` (a lit rung) the
# powered-off output must fail verify, and a restore request must relight it.
_vrc=0
"$VIGILANT" verify lock >"$T/vout" 2>&1 || _vrc=$?
[ "$_vrc" = 1 ] || { cat "$T/vout" >&2; fail "verify lock passed (rc $_vrc)
with every output powered off: a locker that cannot be seen to unlock"; }
VIGILANCE_AUDIT_SETTLE=0 VIGILANCE_SOURCE=manual "$VIGILANT" go lock atmost \
  >>"$T/out" 2>>"$T/stderr" || fail "the repairing restore request failed"
[ "$(_power)" = on ] || { logsince >&2; fail "a restore request at 'lock'
left the output off under a running locker"; }
locker_up || fail "relighting the output ended the locker"

# --- THE SAME QUESTION ON WAYFIRE, dragonfly's compositor ------------------
# The tier's sway is root's; wayfire runs as `vig`. Asked raw, with no
# provider in between: does `swaylock -f` (which returns only once it has
# locked) finish within the hook bound when wayfire's outputs are off?
_wf=skipped
_vuid=$(id -u vig 2>/dev/null || true)
if [ -n "$_vuid" ] && pgrep -u "$_vuid" -x wayfire >/dev/null 2>&1; then
  _vrun=/run/user/$_vuid
  _wl=$(basename "$(ls "$_vrun"/wayland-? 2>/dev/null | head -1)")
  _asvig() {
    runuser -u vig -- env XDG_RUNTIME_DIR="$_vrun" WAYLAND_DISPLAY="$_wl" "$@"
  }
  _asvig wlopm --off '*' >/dev/null 2>&1 || fail "wlopm could not power
wayfire's outputs off, so the wayfire case would prove nothing"
  _asvig wlopm | grep -q ' off$' || fail "fixture: wayfire reports no output
off after wlopm --off"
  _src=0
  _asvig timeout 10 swaylock -f -c 000000 >"$T/wf-lock.log" 2>&1 || _src=$?
  _wfl=$(pgrep -u "$_vuid" -x swaylock || true)
  _asvig wlopm --on '*' >/dev/null 2>&1 || true
  [ -z "$_wfl" ] || kill $_wfl 2>/dev/null || true
  if grep -q 'Missing ext-session-lock' "$T/wf-lock.log"; then
    fail "harness: the guest's wayfire offers no ext-session-lock (its
session-lock plugin is not loaded), so the wayfire lock cannot be asked"
  fi
  [ "$_src" = 0 ] && [ -n "$_wfl" ] || { cat "$T/wf-lock.log" >&2; fail "ON
WAYFIRE, swaylock -f did not lock with outputs off within 10s (rc $_src,
locker pids '${_wfl}'). This is the 2026-12-29 dragonfly timeout: a lock that
depends on the screen being on"; }
  _wf=locked
fi

pass "sway: locked with outputs off, flagged and relit; wayfire: $_wf"
