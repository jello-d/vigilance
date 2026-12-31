#!/bin/sh
# test/outstanding.t - a hook failure is OUTSTANDING until that hook runs
# clean again.
#
# An alert says something went wrong once. The flag a human reads (tackup's
# intervention-required) needs to know whether it is STILL wrong, or it stays
# up until cleared by hand: a lock hook that timed out on 2026-12-29, its
# cause fixed and every lock since clean, kept the desk flagged for two days.
#
# So vigilant keeps a ledger (beside its log, not in the tmpfs RUN_DIR) and
# answers `vigilant outstanding` with the recheck contract: 0 still needed, 1
# resolved, 2 cannot tell. Each alert that has an answer carries the command
# as VIGILANCE_ALERT_RECHECK. Pinned here:
#
#   - a failing act or verify hook is outstanding; the alert carries a
#     recheck that says so when run as a sink would (a shell, none of the
#     caller's environment)
#   - n/a is not "clean": a hook with nothing to do has not shown the fault
#     gone
#   - a tier is part of the key: the act hook of the same name running clean
#     does not resolve a VERIFY failure
#   - a report failure is never outstanding (it never alerts)
#   - a hook no longer wired is shown and not counted
#   - an unreadable ledger is 2, and an unwritable one hands the sink
#     `exit 2`, never a recheck that would clear the flag falsely
set -eu
. "$(dirname "$0")/harness_lib"
. "$(dirname "$0")/scenario_lib"
scenario_init outstanding

L=$T/vigilance-outstanding   # beside VIGILANCE_LOG ($T/vigilant.log)
mkdir -p "$VIGILANCE_HOOK_ROOT/alert.d"
cat > "$VIGILANCE_HOOK_ROOT/alert.d/10-sink" <<EOF
#!/bin/sh
printf '%s|%s|%s\n' "\$VIGILANCE_ALERT_KIND" "\$VIGILANCE_ALERT_MSG" \
  "\${VIGILANCE_ALERT_RECHECK-UNSET}" >> "$T/alerts"
EOF
chmod +x "$VIGILANCE_HOOK_ROOT/alert.d/10-sink"
: > "$T/alerts"
VIGILANCE_ALERT_COOLDOWN=0; export VIGILANCE_ALERT_COOLDOWN

_outst() {   # -> SRC (exit), SOUT (output)
  SRC=0
  SOUT=$("$VIGILANT" outstanding 2>&1) || SRC=$?
}
# The recheck as intervention-required runs it: a stored string, a shell,
# and none of this test's VIGILANCE_* environment.
_recheck() {   # -> RRC
  _rc_cmd=$(sed -n 's/^hook-failed|[^|]*|//p' "$T/alerts" | tail -n 1)
  [ -n "$_rc_cmd" ] && [ "$_rc_cmd" != UNSET ] \
    || fail "the hook-failed alert carried no recheck: $(cat "$T/alerts")"
  RRC=0
  env -u VIGILANCE_LOG -u VIGILANCE_RUN_DIR -u VIGILANCE_HOOK_ROOT \
    -u VIGILANCE_MACHINE_HOOKS \
    sh -c "$_rc_cmd" >/dev/null 2>&1 || RRC=$?
}

# --- 0. nothing has failed: nothing stands ---------------------------------
_outst
[ "$SRC" = 1 ] || fail "an empty ledger said $SRC, want 1: $SOUT"

# --- 1. a failing ACT hook stands, and the alert carries the recheck --------
hook sleep 10-bad 4
go lock
go sleep
expect_rc 1
[ -f "$L/sleep@10-bad" ] || fail "no ledger entry for the failed sleep hook
(ledger: $(ls "$L" 2>&1))"
_outst
[ "$SRC" = 0 ] || fail "an outstanding failure said $SRC, want 0: $SOUT"
echo "$SOUT" | grep -q "OUTSTANDING since .*: sleep hook 10-bad failed (rc=4)" \
  || fail "outstanding did not name the failure: $SOUT"
_recheck
[ "$RRC" = 0 ] || fail "the stored recheck said $RRC while the failure stands"
grep '^drift-repaired\|^drift' "$T/alerts" | grep -qv UNSET \
  && fail "a kind with no resolution carried a recheck: $(cat "$T/alerts")"

# --- 2. n/a is not clean ---------------------------------------------------
go open
hook sleep 10-bad 78
go lock
go sleep
_outst
[ "$SRC" = 0 ] || fail "an n/a run resolved the outstanding failure: $SOUT"

# --- 3. the same hook running clean resolves it ----------------------------
go open
hook sleep 10-bad 0
go lock
go sleep
expect_rc 0
_outst
[ "$SRC" = 1 ] || fail "a clean run left the failure outstanding ($SRC): $SOUT"
grep -q "RESOLVED: sleep hook 10-bad ran clean" "$VIGILANCE_LOG" \
  || fail "the resolution was not logged"
_recheck
[ "$RRC" = 1 ] || fail "the stored recheck said $RRC once resolved, want 1"

# --- 4. the tier is part of the key ----------------------------------------
go open
hook sleep.verify 20-chk 1
"$VIGILANT" verify sleep >/dev/null 2>&1 || true
[ -f "$L/sleep.verify@20-chk" ] || fail "a failed verify hook did not stand
(ledger: $(ls "$L" 2>&1))"
hook sleep 20-chk 0
go lock
go sleep
_outst
[ "$SRC" = 0 ] || fail "an ACT hook's clean run resolved a VERIFY failure"
hook sleep.verify 20-chk 0
"$VIGILANT" verify sleep >/dev/null 2>&1 || true
_outst
[ "$SRC" = 1 ] || fail "a clean verify left its failure outstanding: $SOUT"

# --- 5. a report failure never stands --------------------------------------
go open
hook unlock.report 30-rep 6
go lock
go open
[ ! -e "$L/unlock.report@30-rep" ] || fail "a report failure stood"

# --- 6. unwired: shown, not counted ----------------------------------------
hook lock 40-gone 3
go lock
_outst
[ "$SRC" = 0 ] || fail "the lock hook failure did not stand: $SOUT"
rm -f "$VIGILANCE_HOOK_ROOT/lock.d/40-gone"
_outst
[ "$SRC" = 1 ] || fail "an unwired hook's failure still counted ($SRC)"
echo "$SOUT" | grep -q "no longer wired" \
  || fail "the unwired entry was not shown: $SOUT"

# --- 7. clear is a human's ack ---------------------------------------------
"$VIGILANT" outstanding clear 2>/dev/null
_outst
[ "$SRC" = 1 ] || fail "after clear: $SRC: $SOUT"
[ -z "$(ls "$L")" ] || fail "clear left entries: $(ls "$L")"
_u=0; "$VIGILANT" outstanding bogus 2>/dev/null || _u=$?
[ "$_u" = 2 ] || fail "outstanding bogus exited $_u, want 2"

# --- 8. cannot tell is 2, both ways ----------------------------------------
go open
hook lock 50-bad 5
go lock
# ROOT READS A MODE-000 DIRECTORY (the VM guest runs the suite as root), so
# there the unreadable half is not checked, and the verdict says so.
_unread="unreadable 2"
if [ "$(id -u)" = 0 ]; then
  _unread="unreadable unchecked (root)"
else
  chmod 000 "$L"
  _outst
  chmod 755 "$L"
  [ "$SRC" = 2 ] || fail "an unreadable ledger said $SRC, want 2"
fi
"$VIGILANT" outstanding clear 2>/dev/null
# unwritable: a FILE where the ledger directory belongs
rmdir "$L"
: > "$L"
: > "$T/alerts"
go open
go lock
grep -q '^hook-failed|lock hook 50-bad failed (rc=5)|exit 2$' "$T/alerts" \
  || fail "an unwritable ledger did not hand the sink 'exit 2':
$(cat "$T/alerts")"

# a path the stored one-line recheck cannot carry: a quote in the hook root
rm -f "$L"
_q="$T/it's"
mkdir -p "$_q/lock.d" "$_q/alert.d"
cp "$VIGILANCE_HOOK_ROOT/lock.d/50-bad" "$_q/lock.d/"
cp "$VIGILANCE_HOOK_ROOT/alert.d/10-sink" "$_q/alert.d/"
: > "$T/alerts"
go open
VIGILANCE_HOOK_ROOT=$_q go lock
grep -q '^hook-failed|lock hook 50-bad failed (rc=5)|exit 2$' "$T/alerts" \
  || fail "a quote in a pinned path did not hand the sink 'exit 2':
$(cat "$T/alerts")"

_m="fail stays, n/a keeps, clean clears, tiers apart, unwired uncounted"
pass "$_m, $_unread, unwritable exit 2"
