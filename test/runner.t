#!/bin/sh
# test/runner.t - test/run names every test that did not pass, whatever shape
# its ending took.
#
# The runner is the one file whose silence nobody notices: when it fails to
# name a broken test, the summary still says FAILED and every line above it
# reads `ok`. A test killed by a signal did exactly that (perf.t, hung and
# stopped by hand, left "Terminated" and nothing else). So each ending gets a
# fake test here, run by a COPY of the runner in a scratch dir, so the real
# suite is never re-entered.
set -eu
. "$(dirname "$0")/harness_lib"
harness_init runner

D=$T/suite/test
mkdir -p "$D"
cp "$HERE/test/run" "$D/run"
printf 'echo "ok   fine"\n' > "$D/fine.t"
printf 'echo "FAIL named: boom" >&2\necho detail >&2\nexit 1\n' > "$D/named.t"
printf 'echo noise\nkill -TERM $$\n' > "$D/killed.t"
printf 'exit 3\n' > "$D/mute.t"
printf 'echo chatter\n' > "$D/verdictless.t"

_rc=0
sh "$D/run" > "$T/out" 2>&1 || _rc=$?
_show() { cat "$T/out" >&2; }

[ "$_rc" != 0 ] || { _show; fail "a suite with four broken tests exited 0"; }
grep -q '^killed.t: FAILED without a verdict (rc=143)' "$T/out" \
  || { _show; fail "a test killed by a signal, leaving only noise, was not
named: the summary would say FAILED with no failing file in sight"; }
grep -q '^mute.t: FAILED with NO OUTPUT (rc=3)' "$T/out" \
  || { _show; fail "a test that failed silently was not named"; }
grep -q '^verdictless.t: NO VERDICT' "$T/out" \
  || { _show; fail "a test exiting 0 without pass or skip was not named"; }
# A test that named itself says so once: a second, runner-written line would
# bury its own message under a vaguer one.
grep -q '^named.t:' "$T/out" \
  && { _show; fail "a test that printed its own FAIL got a second verdict"; }
grep -q '^FAIL named: boom' "$T/out" \
  || { _show; fail "a test's own FAIL line did not reach the output"; }
grep -q '^fine.t:' "$T/out" \
  && { _show; fail "a passing test was reported as broken"; }

pass "4 broken endings each named once (killed, mute, verdictless, \
self-named) and 1 pass left alone"
