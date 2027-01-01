#!/bin/sh
# test/fault-userbus.t - the user bus dies, so no transient unit can start.
#
# FAULT: user-bus-killed.
#
# WHY IT MATTERS. The provider starts swaylock as a transient `--user` unit
# and locker-up asks systemd whether it is active, so the lock leaned on the
# per-user manager. This once asserted that the lock FAILS loudly here, as the
# honest answer. Since 2026-12-30 the answer is better: being locked does not
# depend on systemd. The provider starts the locker directly, says so, and a
# watcher crosses `unlock` when it exits.
#
# A FALSE GREEN IS STILL THE FAILURE: `go lock` returning 0 with no locker
# running would tell lock-on-sleep.service the session is secured, so the
# locker's presence is asserted, not only the exit status.
#
# THE USER MANAGER IS REALLY STOPPED, not simulated. The faults file forbids
# faking a process, and DBUS_SESSION_BUS_ADDRESS trickery would be exactly that.
#
# MY FIRST INJECTION WAS WRONG AND THE PRECONDITION CAUGHT IT. Stopping
# `dbus.socket` does NOT stop `systemd-run --user`: it reaches the user MANAGER,
# and the socket is re-activatable on demand anyway, so the probe below found
# the bus perfectly usable and the scenario refused to run. That is the
# assert-the-precondition rule paying for itself: without it, every assertion
# here would have passed against a machine with nothing wrong.
#
# IT RESTORES THE BUS IN THE TRAP, on an abort too: this scenario shares
# a boot with every other one, and a guest with no user bus fails each of them
# afterwards in a way that looks like their own bug.
set -eu
. "$(dirname "$0")/harness_lib"
. "$(dirname "$0")/session_lib"
session_init fault-userbus

BUS_DOWN=0
_restore_bus() {
  [ "$BUS_DOWN" = 1 ] || return 0
  systemctl start "user@$(id -u).service" >/dev/null 2>&1 || true
  # The manager takes a moment to accept connections again, and everything after
  # this point is about whether the ladder RECOVERS, so waiting is part of the
  # restore rather than part of a test.
  _rb=0
  while [ "$_rb" -lt 30 ]; do
    if systemctl --user show -p Version >/dev/null 2>&1; then break; fi
    sleep 0.5; _rb=$((_rb + 1))
  done
  # AND RE-IMPORT THE ENVIRONMENT, because a restarted user manager loses it.
  # That is not a harness convenience: it IS the documented --user dependency,
  # which is that a transient unit inherits the MANAGER's environment and not
  # its caller's. A real session imports WAYLAND_DISPLAY at login, so a restore
  # that skipped it would leave the guest unable to lock and the recovery case
  # would report a product failure about the injection's own wreckage.
  systemctl --user import-environment WAYLAND_DISPLAY XDG_RUNTIME_DIR \
    >/dev/null 2>&1 || true
  BUS_DOWN=0
}
scratch_on_exit '_restore_bus; session_done'

wire lock '' systemd-locker
wire lock .verify locker-up

# --- given: the lock works, so the fault is the only difference -------------
"$VIGILANT" go lock >>"$T/out" 2>>"$T/stderr" \
  || fail "go lock failed before the fault was injected, so nothing below is
attributable to the bus"
await 15 locker_up || fail "no locker came up before the fault"
"$VIGILANT" force open >/dev/null 2>&1 || true
systemctl --user stop screen-lock.service >/dev/null 2>&1 || true

# --- THE FAULT --------------------------------------------------------------
# The whole user instance, which is what "no per-user bus" means to anything
# that wants a transient --user unit. This is also the honest shape of the
# outside-integrator case: a stack with no user manager at all.
systemctl stop "user@$(id -u).service" >/dev/null 2>&1 || true
BUS_DOWN=1
# THE PRECONDITION, ASSERTED. If the bus is still reachable the whole scenario
# passes for the wrong reason, which is the rule every cell in this matrix
# follows. `systemd-run --user` is the exact call the provider makes.
if systemd-run --user --collect --unit=vig-bus-probe.service \
     -- /bin/true >/dev/null 2>&1; then
  systemctl --user stop vig-bus-probe.service >/dev/null 2>&1 || true
  fail "the user bus is still usable after stopping it, so this scenario would
prove nothing. systemd-run --user still succeeded"
fi

# --- 1. THE LOCK MUST FAIL, LOUDLY -----------------------------------------
# --- 1. WITH NO USER BUS THE SESSION STILL LOCKS ---------------------------
# This case once asserted the lock FAILED here, loudly, as the honest answer:
# the locker ran only as a --user unit. Being locked outranks the bookkeeping,
# so the provider now starts the locker directly when the manager cannot be
# reached, and a detached watcher crosses `unlock` when it exits.
_rc=0
"$VIGILANT" go lock >>"$T/out" 2>>"$T/stderr" || _rc=$?
[ "$_rc" = 0 ] || { tail -5 "$T/stderr" >&2; fail "with no user bus, go lock
failed (rc=$_rc): the session is not locked because systemd is down"; }
await 10 locker_up || fail "go lock succeeded with no user bus, but no locker
is running: a false green on the security edge"

# --- 2. AND IT SAYS WHY: the bus named, the direct start named --------------
grep -q 'DIRECTLY, outside systemd' "$T/stderr" 2>/dev/null || fail "the
direct locker start was not said aloud: $(grep -i 'swaylock provider' \
"$T/stderr" 2>/dev/null | tail -3)"
grep -qE 'user bus|did not answer' "$T/stderr" 2>/dev/null || fail "the
provider did not name the unreachable manager as the cause"

# --- 3. THE CHECKS AGREE THE SESSION IS SECURED ------------------------------
"$VIGILANT" verify lock >>"$T/out" 2>>"$T/stderr" || fail "verify lock failed
over a directly started locker: locker-up must see the PROCESS when the unit
cannot be asked"

# --- 3b. AND ITS EXIT IS AN UNLOCK ------------------------------------------
# Without a unit there is no ExecStopPost; the watcher is what moves the
# record, or the ladder would sit at `lock` over an unlocked session.
pkill -x swaylock >/dev/null 2>&1 || true
_open() { [ "$(depth)" = open ]; }
await 10 _open || { logsince >&2; fail "the direct locker exited and the
record stayed at '$(depth)': nothing crossed unlock"; }
said 'cross unlock: lock -> open src=locker-exit' || fail "the unlock after a
direct locker was not attributed to locker-exit. The log since the lock:
$(logsince | tail -25)"

# --- 4. AND IT RECOVERS WHEN THE BUS COMES BACK ----------------------------
# A transient fault that leaves the ladder unable to lock has become permanent.
_restore_bus
await 15 systemd-run --user --collect --unit=vig-bus-probe2.service \
  -- /bin/true || fail "the user bus did not come back; recovery is unjudgeable"
systemctl --user stop vig-bus-probe2.service >/dev/null 2>&1 || true
"$VIGILANT" force open >/dev/null 2>&1 || true
"$VIGILANT" go lock >>"$T/out" 2>>"$T/stderr" \
  || fail "with the bus restored, the machine still could not lock"
await 15 locker_up || fail "the recovered lock crossed its edge and brought up
no locker"

pass
