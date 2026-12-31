#!/bin/sh
# test/session-sleep-guard.t - a real suspend locks the session first, as
# that session's user, and the guard is re-armed after (docs/session-scope.md).
#
# VM ONLY: a real logind, a real systemd-inhibit under polkit, a real S3. The
# stub tier (session-scope.t) proves what the listener does with logind's
# signals; this proves logind sends them as the listener expects, that an
# unprivileged session may take the inhibitor, and that logind waits for it.
#
# The lockable account is a second user with its own Class=user session, so
# this is also the "not the installing user" case the root lock-on-sleep
# unit could never cover.
set -eu
. "$(dirname "$0")/harness_lib"
. "$(dirname "$0")/session_lib"
session_init session-sleep-guard
require suspend

# REPLACES harness_lib's trap, so its scratch removal is chained here with
# the literal it baked in, never `rm -rf` of a variable.
# shellcheck disable=SC2064  # expanding _T_LITERAL now is the point
trap "lockable_stop; session_done; rm -rf $_T_LITERAL" EXIT INT TERM HUP

[ -x "$LOCKABLE_V" ] || fail "no published vigilant at $LOCKABLE_V"
lockable_start   # asserts the listener is up and its inhibitor held
lockable_as "$LOCKABLE_V" force open >/dev/null 2>&1 || true
[ "$(lockable_depth)" = open ] \
  || fail "fixture: depth is '$(lockable_depth)', not open"

_vl=$(lockable_log)
_p0=$(wc -l 2>/dev/null < "$_vl" || echo 0)
_t0=$(date +%s)
# THROUGH LOGIND, the way a real box suspends (lid, key, idle, menu). The
# substrate's `rtcwake -m mem` writes /sys/power/state directly, so logind
# sends no PrepareForSleep and nothing is ever asked to wait: measured here,
# the first run of this cell saw no signal at all. So rtcwake only sets the
# alarm (`-m no`) and logind does the suspend.
command -v rtcwake >/dev/null 2>&1 || fail "no rtcwake to set the wake alarm"
# EVIDENCE, kept for a failure: what logind actually sent across the cycle
# (the listener matches these lines), and what the suspend itself said.
gdbus monitor --system --dest org.freedesktop.login1 > "$T/signals" 2>&1 &
_gm=$!
sleep 1
_src=0
{ rtcwake -m no -s 8 && systemctl suspend; } > "$T/suspend.out" 2>&1 \
  || _src=$?
# `systemctl suspend` only queues the job: wait for logind to say it resumed.
_i=0
while [ "$_i" -lt 120 ] \
    && ! grep -q 'PrepareForSleep (false' "$T/signals" 2>/dev/null; do
  sleep 0.5; _i=$((_i + 1))
done
sleep 2
kill "$_gm" 2>/dev/null || true
wait "$_gm" 2>/dev/null || true
if ! grep -q 'PrepareForSleep (false' "$T/signals" 2>/dev/null; then
  _src="$_src, and logind never said it resumed"
fi
_evidence() {
  echo "--- suspend (rc=$_src):"; cat "$T/suspend.out"
  echo "--- logind signals across it:"; grep -v '^$' "$T/signals" | head -20
  echo "--- the listener's journal:"
  journalctl --no-pager -q _UID="$(id -u "$LOCKABLE_USER")" -n 25 2>&1 \
    | cut -c1-200
}
[ "$_src" = 0 ] || fail "the suspend cycle failed: $(_evidence)"
_el=$(( $(date +%s) - _t0 ))

# The resume re-take is asynchronous: give the listener a moment.
_i=0
while [ "$_i" -lt 40 ] && ! lockable_guarded; do
  sleep 0.25; _i=$((_i + 1))
done
_new=$(tail -n +$((_p0 + 1)) "$_vl" 2>/dev/null || true)

printf '%s\n' "$_new" | grep -q "cross lock: open -> lock src=suspend" \
  || fail "a real suspend did not lock $LOCKABLE_USER's session first
(src=suspend). Its log since the suspend:
$_new
$(_evidence)"
[ "$(lockable_depth)" = lock ] || fail "after the suspend the depth is
'$(lockable_depth)', not lock"
lockable_guarded || fail "after resume the listener did not re-take its sleep
inhibitor, so the NEXT suspend would not wait for the lock: $(_evidence)"
# The bound held: logind's delay is 30s at most; the guard is 20.
[ "$_el" -lt 60 ] || fail "the suspend cycle took ${_el}s: the inhibitor was
held past the lock instead of released"

pass "real S3: locked as $LOCKABLE_USER (src=suspend), re-armed after, ${_el}s"
