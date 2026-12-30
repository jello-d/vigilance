#!/bin/sh
# test/fault-usermgr-hang.t - the user manager HANGS: the session still locks.
#
# FAULT: user-manager-hung.
#
# THE 2026-12-29 SHAPE. A manual lock on dragonfly spent its whole 10s hook
# budget inside the provider before `systemd-run` was reached, so no locker
# started. A hung `systemctl --user` is one candidate. fault-userbus.t
# covers a manager that is GONE (calls fail at once); this one FREEZES it with
# SIGSTOP, so every call blocks, which is the case a bound has to catch.
#
# Asserted: `go lock` succeeds inside the hook budget, a locker is really up,
# the direct start is said aloud, verify agrees, and the locker's exit crosses
# unlock. The manager is CONTINUED in the trap, on an abort too, because this
# shares a boot with every other scenario.
set -eu
. "$(dirname "$0")/harness_lib"
. "$(dirname "$0")/session_lib"
session_init fault-usermgr-hang

_mgr=$(systemctl show -p MainPID --value "user@$(id -u).service" 2>/dev/null \
  || true)
case "$_mgr" in ''|0|*[!0-9]*) fail "no user manager pid for uid $(id -u),
so there is nothing to freeze and this scenario would prove nothing" ;; esac
FROZEN=0
_thaw() {
  [ "$FROZEN" = 1 ] || return 0
  kill -CONT "$_mgr" 2>/dev/null || true
  FROZEN=0
}
trap '_thaw; pkill -x swaylock >/dev/null 2>&1 || true; session_done
rm -rf "$T"' EXIT INT TERM HUP

wire lock '' systemd-locker
wire lock .verify locker-up
"$VIGILANT" force open >/dev/null 2>&1 || true

kill -STOP "$_mgr"
FROZEN=1
# THE PRECONDITION: a frozen manager must make a status query HANG. If it
# answers, the freeze did not take and every assertion below is about a
# healthy box.
if timeout 3 systemctl --user show -p Version >/dev/null 2>&1; then
  fail "systemctl --user still answers with its manager stopped; the fault did
not take"
fi

_t0=$(date +%s)
_rc=0
"$VIGILANT" go lock >>"$T/out" 2>>"$T/stderr" || _rc=$?
_dt=$(( $(date +%s) - _t0 ))
[ "$_rc" = 0 ] || { tail -5 "$T/stderr" >&2; logsince >&2; fail "with the
user manager hung, go lock failed (rc=$_rc) after ${_dt}s: the 2026-12-29
stall, where nothing locked"; }
[ "$_dt" -le 12 ] || fail "with the user manager hung, go lock took ${_dt}s;
the steps must fit the hook's 10s budget"
await 5 locker_up || fail "go lock succeeded with the manager hung, but no
locker is running"
said "HOOK TIMED OUT" && { logsince >&2; fail "the provider still ran past
its hook bound with the manager hung"; }
grep -q 'DIRECTLY, outside systemd' "$T/stderr" || fail "the direct start was
not said aloud: $(grep -i 'swaylock provider' "$T/stderr" | tail -3)"

_vrc=0
"$VIGILANT" verify lock >>"$T/out" 2>>"$T/stderr" || _vrc=$?
[ "$_vrc" = 0 ] || fail "verify lock failed over a running locker with the
manager hung: locker-up must bound its systemctl and see the process"

pkill -x swaylock >/dev/null 2>&1 || true
_open() { [ "$(depth)" = open ]; }
await 10 _open || { logsince >&2; fail "the direct locker exited and the
record stayed at '$(depth)'"; }
said 'cross unlock: lock -> open src=locker-exit' || fail "the unlock after a
direct locker was not attributed to locker-exit"

_thaw
pass "locked in ${_dt}s with the user manager frozen, verified, unlocked"
