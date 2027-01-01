#!/bin/sh
# test/perf.t - the runner's own cost per crossing, which nothing guarded.
#
# THE REGRESSION THIS EXISTS FOR ALREADY HAPPENED. Single-sourcing the ladder
# made `_intent_of` spawn an `awk` per call, and it is called once per HOOK per
# edge: 1210ms against 1128ms for a lock+unlock pair, ~7% on the security path.
# It was found by going looking during a debt review, months later. Nothing in
# the suite could have seen it, and the reasoning that let it through ("80ms
# is noise against a 25s budget") is TRUE and is also exactly how a real
# regression ships.
#
# COUNTS, NOT MILLISECONDS, and that choice is what makes this worth having. A
# wall-clock assertion on a shared developer box is flaky, and a flaky test is
# one people re-run until it goes green; a fork count is deterministic
# (measured: identical across repeated runs and both substrates) and it is
# ALSO the actual defect: the regression was a process spawned per hook, not
# a slow algorithm.
#
# HOW: every external the runner can reach is replaced by a counting shim, and
# PATH is set to that dir ALONE. A command this file forgot to shim therefore
# fails to resolve and the crossing breaks, which case 1 asserts against, so
# an incomplete shim list is a loud failure rather than a silent undercount.
#
# WHAT IT CANNOT SEE: the hooks' own internals. A hook is exec'd directly, and
# what it spawns is the integrator's business, not the runner's. That boundary
# is the point: `report`'s budget section already covers hook count x bound.
set -eu
. "$(dirname "$0")/harness_lib"
harness_init perf

VIGILANT=$HERE/bin/vigilant

# THE SHIMS. Every tool the runner might invoke, from the vendored shim_lib
# (canonical: agent-tools lib/test/shim_lib). Each one runs its tool with every
# OTHER shim and then the original PATH, because the obvious `exec REAL` on a
# shims-only PATH loops forever when REAL is a wrapper that runs "the next rm
# on PATH" (Claude Code's rm-guard): this file once hung 75 minutes so. The
# RUNNER's PATH is still the shims alone, so a forgotten tool fails loudly.
. "$HERE/test/shim_lib"
shim_init "$T/shim" "$T/calls"
shim_count awk sed date cat head tail tr cut grep wc cksum basename dirname \
  mkdir rm ln mv cp timeout sort uniq stat id hostname sleep pgrep pkill \
  systemctl loginctl readlink find xargs touch chmod comm expr od logger \
  notify-send systemd-cat busctl setsid mktemp sh
SHIM=$(shim_path)

# ONE MEASUREMENT: a lock+unlock pair with N no-op hooks on each edge, from a
# fresh runtime dir so nothing depends on what a previous case left behind.
#
# The hooks record through a SHELL BUILTIN, deliberately: an `echo` into a file
# forks nothing, so proving the hooks ran costs nothing that this counts.
_measure() {   # <hooks per edge> -> prints the total external count
  _m_d=$T/m$1
  rm -rf "$_m_d"
  mkdir -p "$_m_d/hooks/lock.d" "$_m_d/hooks/unlock.d" "$_m_d/run" "$_m_d/mach"
  # THE SESSION DEFAULTS ROOT IS PINNED, present, safe and empty: the shape
  # every tackup box has. Unpinned, this counted whatever the developer's
  # /etc/xdg/vigilance/hooks was (its safety `find` and `awk` appeared the
  # day tackup placed it: 56 -> 60 with no change here).
  mkdir -p "$_m_d/sess"
  chmod 755 "$_m_d/sess"
  _m_i=1
  while [ "$_m_i" -le "$1" ]; do
    for _m_e in lock unlock; do
      printf '#!/bin/sh\necho ran >> "%s"\nexit 0\n' "$_m_d/ran" \
        > "$_m_d/hooks/$_m_e.d/$_m_i-noop"
      chmod +x "$_m_d/hooks/$_m_e.d/$_m_i-noop"
    done
    _m_i=$((_m_i + 1))
  done
  true > "$T/calls"
  true > "$_m_d/ran"
  for _m_v in lock open; do
    # VIGILANCE_HOOK_PATH so the shims count the `timeout` that wraps each
    # hook as well: the runner sets PATH for a hook invocation, so without it
    # the bound's own fork resolves from the real PATH and goes unseen. That
    # would understate the per-hook cost by one and, worse, measure a runner
    # whose hooks are UNBOUNDED, which is not the shipped configuration.
    env -i PATH="$SHIM" HOME="$HOME" \
      VIGILANCE_HOOK_ROOT="$_m_d/hooks" VIGILANCE_MACHINE_HOOKS="$_m_d/mach" \
      VIGILANCE_RUN_DIR="$_m_d/run" VIGILANCE_LOG="$_m_d/log" \
      VIGILANCE_HOOK_PATH="$SHIM" VIGILANCE_SESSION_HOOKS="$_m_d/sess" \
      VIGILANCE_SESSION_HOOKS_UID="$(id -u)" \
      "$VIGILANT" go "$_m_v" >/dev/null 2>>"$T/stderr" \
      || { printf 'CROSSING FAILED (go %s)\n' "$_m_v" >&2; return 1; }
  done
  # THE TIMER'S sh AND sleep ARE A RACE, not a cost: run_bounded kills each
  # hook's timer when the hook exits, and whether the timer had exec'd them
  # yet is timing (measured: 1 to 2 of each for 4 hook runs). Counted apart
  # (_timer) and bounded there, so the two checks below stay exact.
  awk '$0 == "sh" || $0 == "sleep" { next } { n++ } END { print n + 0 }' \
    "$T/calls"
}

# --- 1. THE PRECONDITIONS, or every number below is about nothing -----------
_n2=$(_measure 2) || fail "a crossing failed under the shimmed PATH. The usual
cause is a tool this file does not shim: PATH is the shim dir ALONE, so an
unshimmed command cannot resolve. Add it to _tools, and note that the miss
was LOUD, which is why the list is exhaustive rather than trusted.
$(tail -3 "$T/stderr" 2>/dev/null)"
_ran=$(wc -l < "$T/m2/ran" | tr -d ' ')
[ "$_ran" = 4 ] || fail "expected 4 hook runs (2 hooks x 2 edges), saw $_ran.
The count below would be measuring a traversal that did not happen"
# AND THE BOUND WAS IN FORCE, and it is the SESSION bound (run-bounded,
# which setsids each hook), not the timeout(1) fallback. Without this the file
# would happily certify a cheaper runner that had stopped bounding its hooks,
# or had fallen back to a bound that misses their children: a cost reduction
# that is a safety regression, and the one this test could be read as
# encouraging.
_tmo=$(grep -c '^setsid$' "$T/calls" 2>/dev/null) || :; _tmo=${_tmo:-0}
[ "$_tmo" -ge 4 ] || fail "the per-hook session bound did not run (setsid
$_tmo times for 4 hook invocations). Either the shim list lost setsid or the
runner stopped bounding its hooks in a session; the second is a security
regression this must not pass"

# --- 2. THE MARGINAL COST PER HOOK, which is the invariant ------------------
# The historical defect added ONE spawn per hook per edge. A total alone cannot
# see that (it moves with the fixed cost too), so the claim is the SLOPE:
# measure at two hook counts and divide.
#
# Measured on 2026-09-29: 1.5 per hook run. It was 4 when this file was written:
# the state dir (`mkdir`), the kind string (`tr`), the hook name (`basename`)
# and the bound (`timeout`), and writing the guard is what made the first
# three visible as forks that the shell does for nothing. Only the bound is
# unavoidable, and it is the one that must never be optimised away.
_timer=$(awk '$0 == "sh" || $0 == "sleep" { n++ } END { print n + 0 }' \
  "$T/calls")
[ "$_timer" -le 8 ] || fail "the session bound's timers ran sh or sleep
$_timer times for 4 hook runs; at most one of each per hook is its cost"
_n8=$(_measure 8) || fail "the 8-hook crossing failed"
# IN TENTHS, because the honest figure is not a whole number and rounding hides
# a regression. The per-hook state dir is created only when missing, and a hook
# wired on two edges shares one state dir, so the `mkdir` is paid on the first
# crossing and not the second: 1.5 per hook run, not 2.
#
# RE-DERIVED 2027-01-01, 1.5 -> 4.5: the bound became a SESSION per hook
# (libexec/run-bounded, agent-tools' run_bounded), because timeout(1)'s KILL
# reached the hook alone and left its TERM-ignoring children running. Each
# hook run swaps one `timeout` for setsid twice (the hook, its timer), mktemp
# and rm (1.5 per hook: the temp file's rm), plus the timer's sh and sleep,
# counted apart above as the race they are. Measured in the jail: about 2ms a
# hook over timeout(1). Deliberate: the cheaper bound did not bound what
# matters.
_slope=$(( (_n8 - _n2) * 10 / (16 - 4) ))
[ "$_slope" -le 45 ] || fail "the runner now spawns $(( _slope / 10 )).$((
_slope % 10 )) external commands per hook run, against a ceiling of 4.5. With 8
hooks across two edges that is $(( _slope * 16 / 10 )) forks on the security
path where 72 is the measured budget. This is the exact shape of the regression
this file exists for: a helper called once per hook per edge that runs a program
instead of using the shell.

If the cost is deliberate, re-derive the ceiling and say why in the commit,
do not nudge the number. n2=$_n2 n8=$_n8"

# --- 3. AND THE FIXED COST, so startup cannot grow unwatched ---------------
# Everything that is not per-hook: reading the depth, the ladder flattening,
# the lock, the log. Asserted as a ceiling on the small case, because the slope
# above already covers the part that scales.
#
# RE-DERIVED 2026-12-30, 36 -> 42: every crossing now logs what its act tier
# did (`  acted lock: 2 done`), one record per edge at _log's 3 commands, so
# a pair pays 6. Deliberate: a crossing whose hooks all declined read as a
# clean wake, and the record is what says otherwise.
# RE-DERIVED 2027-01-01, 42 -> 56: the session bound's per-hook cost (4 hook
# runs at +3, above) and one `readlink -f` per invocation, which is how the
# runner finds libexec/run-bounded through the /usr/local/bin link.
# RE-DERIVED 2027-01-01, 56 -> 60: 56 was measured with NO session defaults
# root, which no tackup box has any more. Present, the runner pays its
# root-owned check (`find` and `awk`) once per invocation, 2 per pair.
# Deliberate: a session layer another uid can write is refused, not read.
[ "$_n2" -le 60 ] || fail "a lock+unlock pair with 2 hooks per edge now costs
$_n2 external commands, against 60 measured. The slope is unchanged, so this is
STARTUP work: something the runner does once per invocation got more expensive,
and every crossing pays it. Re-derive deliberately rather than raising it."

pass "runner cost: $_n2 for 2 hooks/edge, $_n8 for 8, $(( _slope / 10 )).$((
_slope % 10 )) per hook run"
